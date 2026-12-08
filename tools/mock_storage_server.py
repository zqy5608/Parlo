#!/usr/bin/env python3
"""Local storage servers for trying backups without a real account.

WebDAV: http://127.0.0.1:8767/backups/   user "parlo", password "test-pass"
S3:     http://127.0.0.1:8768            bucket "parlo-backups", region "us-east-1",
        access key "TESTKEY", secret "test-secret", path-style addressing

Files are kept in memory. The S3 server checks each request's Signature V4
itself, so a wrong key or a signing mistake answers 403, as AWS would. Listings
come two keys per page to exercise continuation tokens.
"""

import base64
import hashlib
import hmac
import threading
import urllib.parse
from datetime import datetime, timezone
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape

DAV_USER, DAV_PASSWORD = "parlo", "test-pass"
S3_BUCKET, S3_REGION, S3_KEY, S3_SECRET = "parlo-backups", "us-east-1", "TESTKEY", "test-secret"

dav_files = {}  # path -> (bytes, modified)
dav_folders = set()
s3_objects = {}  # key -> (bytes, modified)
lock = threading.Lock()


class DAVHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print("[dav]", self.command, self.path, fmt % args, flush=True)

    def reply(self, status, body=b"", content_type="text/plain"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def authorized(self):
        expected = "Basic " + base64.b64encode(f"{DAV_USER}:{DAV_PASSWORD}".encode()).decode()
        if self.headers.get("Authorization") == expected:
            return True
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="parlo"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def path_only(self):
        return urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)

    def do_MKCOL(self):
        if not self.authorized():
            return
        path = self.path_only().rstrip("/") + "/"
        with lock:
            if path in dav_folders:
                return self.reply(405)
            dav_folders.add(path)
        self.reply(201)

    def do_PUT(self):
        if not self.authorized():
            return
        path = self.path_only()
        folder = path.rsplit("/", 1)[0] + "/"
        data = self.body()
        with lock:
            if folder not in dav_folders:
                return self.reply(409, b"Parent folder missing")
            existed = path in dav_files
            dav_files[path] = (data, datetime.now(timezone.utc))
        self.reply(204 if existed else 201)

    def do_GET(self):
        if not self.authorized():
            return
        with lock:
            item = dav_files.get(self.path_only())
        if item is None:
            return self.reply(404)
        self.reply(200, item[0], "application/json")

    def do_DELETE(self):
        if not self.authorized():
            return
        with lock:
            existed = dav_files.pop(self.path_only(), None) is not None
        self.reply(204 if existed else 404)

    def do_PROPFIND(self):
        if not self.authorized():
            return
        self.body()
        folder = self.path_only().rstrip("/") + "/"
        with lock:
            if folder not in dav_folders:
                return self.reply(404)
            children = [(p, d) for p, d in dav_files.items() if p.rsplit("/", 1)[0] + "/" == folder]
        parts = ['<?xml version="1.0" encoding="utf-8"?><d:multistatus xmlns:d="DAV:">']
        parts.append(
            f"<d:response><d:href>{escape(urllib.parse.quote(folder))}</d:href><d:propstat><d:prop>"
            "<d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
        )
        for path, (data, modified) in sorted(children):
            parts.append(
                f"<d:response><d:href>{escape(urllib.parse.quote(path))}</d:href><d:propstat><d:prop><d:resourcetype/>"
                f"<d:getcontentlength>{len(data)}</d:getcontentlength>"
                f"<d:getlastmodified>{formatdate(modified.timestamp(), usegmt=True)}</d:getlastmodified>"
                "</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
            )
        parts.append("</d:multistatus>")
        self.reply(207, "".join(parts).encode(), "application/xml; charset=utf-8")


def sigv4_encode(text):
    return urllib.parse.quote(text, safe="-_.~")


class S3Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print("[s3]", self.command, self.path, fmt % args, flush=True)

    def reply(self, status, body=b"", content_type="application/xml"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def error(self, status, code, message):
        body = f"<?xml version='1.0' encoding='UTF-8'?><Error><Code>{code}</Code><Message>{escape(message)}</Message></Error>"
        self.reply(status, body.encode())

    def verified_body(self):
        """The request body, or None after answering 403 when the signature is wrong."""
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("AWS4-HMAC-SHA256 "):
            self.error(403, "AccessDenied", "Missing Signature V4 authorization.")
            return None
        fields = dict(part.strip().split("=", 1) for part in auth[len("AWS4-HMAC-SHA256 "):].split(","))
        access_key, day, region, service, terminator = fields["Credential"].split("/")
        if access_key != S3_KEY:
            self.error(403, "InvalidAccessKeyId", "The access key does not exist.")
            return None
        payload_hash = self.headers.get("x-amz-content-sha256", "")
        if payload_hash != hashlib.sha256(body).hexdigest():
            self.error(400, "XAmzContentSHA256Mismatch", "The body does not match x-amz-content-sha256.")
            return None
        amz_date = self.headers.get("x-amz-date", "")
        split = urllib.parse.urlsplit(self.path)
        pairs = urllib.parse.parse_qsl(split.query, keep_blank_values=True)
        query = "&".join(f"{sigv4_encode(k)}={sigv4_encode(v)}" for k, v in sorted(pairs))
        signed = fields["SignedHeaders"].split(";")
        headers = "".join(f"{name}:{' '.join((self.headers.get(name) or '').split())}\n" for name in signed)
        canonical = "\n".join([self.command, split.path or "/", query, headers, fields["SignedHeaders"], payload_hash])
        scope = f"{day}/{region}/{service}/{terminator}"
        to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
        key = ("AWS4" + S3_SECRET).encode()
        for part in (day, region, service, terminator):
            key = hmac.new(key, part.encode(), hashlib.sha256).digest()
        expected = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, fields["Signature"]):
            print("[s3] canonical request was:\n" + canonical, flush=True)
            self.error(403, "SignatureDoesNotMatch", "The request signature we calculated does not match the signature you provided.")
            return None
        return body

    def target(self):
        """(key or None for the bucket itself), or None after answering 404."""
        path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
        parts = path.lstrip("/").split("/", 1)
        if parts[0] != S3_BUCKET:
            self.error(404, "NoSuchBucket", "The bucket does not exist.")
            return None
        return (parts[1] if len(parts) > 1 and parts[1] else "",)

    def do_PUT(self):
        body = self.verified_body()
        target = body is not None and self.target()
        if not target:
            return
        with lock:
            s3_objects[target[0]] = (body, datetime.now(timezone.utc))
        self.reply(200, b"")

    def do_GET(self):
        if self.verified_body() is None:
            return
        target = self.target()
        if not target:
            return
        key = target[0]
        if key:
            with lock:
                item = s3_objects.get(key)
            if item is None:
                return self.error(404, "NoSuchKey", "The key does not exist.")
            return self.reply(200, item[0], "application/json")
        query = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(self.path).query, keep_blank_values=True))
        prefix = query.get("prefix", "")
        start = int(query.get("continuation-token") or 0)
        with lock:
            keys = sorted(k for k in s3_objects if k.startswith(prefix))
            page = [(k, s3_objects[k]) for k in keys[start:start + 2]]
        truncated = start + 2 < len(keys)
        parts = ['<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">']
        parts.append(f"<Name>{S3_BUCKET}</Name><Prefix>{escape(prefix)}</Prefix><KeyCount>{len(page)}</KeyCount><MaxKeys>2</MaxKeys>")
        parts.append(f"<IsTruncated>{'true' if truncated else 'false'}</IsTruncated>")
        if truncated:
            parts.append(f"<NextContinuationToken>{start + 2}</NextContinuationToken>")
        for key, (data, modified) in page:
            stamp = modified.strftime("%Y-%m-%dT%H:%M:%S.") + f"{modified.microsecond // 1000:03d}Z"
            parts.append(f"<Contents><Key>{escape(key)}</Key><LastModified>{stamp}</LastModified><Size>{len(data)}</Size></Contents>")
        parts.append("</ListBucketResult>")
        self.reply(200, "".join(parts).encode())

    def do_DELETE(self):
        if self.verified_body() is None:
            return
        target = self.target()
        if not target:
            return
        with lock:
            s3_objects.pop(target[0], None)
        self.reply(204, b"")


def main():
    dav = ThreadingHTTPServer(("127.0.0.1", 8767), DAVHandler)
    s3 = ThreadingHTTPServer(("127.0.0.1", 8768), S3Handler)
    threading.Thread(target=dav.serve_forever, daemon=True).start()
    print("WebDAV on http://127.0.0.1:8767/backups/ (parlo / test-pass)", flush=True)
    print(f"S3 on http://127.0.0.1:8768 (bucket {S3_BUCKET}, key {S3_KEY} / {S3_SECRET}, path style)", flush=True)
    s3.serve_forever()


if __name__ == "__main__":
    main()
