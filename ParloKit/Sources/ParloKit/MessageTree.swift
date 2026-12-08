import Foundation

/// A conversation as a tree: every message points to the message it answers.
/// Regenerating a reply or editing a message adds a sibling, so earlier
/// versions stay available, and the chat shows one path from the root to a
/// chosen leaf.
public struct MessageTree<ID: Hashable & Sendable>: Sendable {
    public struct Node: Sendable {
        public var id: ID
        public var parentID: ID?
        public var createdAt: Date

        public init(id: ID, parentID: ID?, createdAt: Date) {
            self.id = id
            self.parentID = parentID
            self.createdAt = createdAt
        }
    }

    private var nodes: [ID: Node] = [:]
    /// Children of each node, oldest first; the key `nil` holds the roots.
    private var childrenByParent: [ID?: [Node]] = [:]

    public init(_ nodes: [Node]) {
        for var node in nodes {
            // A message can't follow itself; treat a self-link as no parent.
            if node.parentID == node.id { node.parentID = nil }
            self.nodes[node.id] = node
        }
        for node in self.nodes.values {
            // A parent that no longer exists makes the node a root.
            let parent = node.parentID.flatMap { self.nodes[$0] == nil ? nil : $0 }
            childrenByParent[parent, default: []].append(node)
        }
        for key in childrenByParent.keys {
            childrenByParent[key]?.sort { $0.createdAt < $1.createdAt }
        }
    }

    public var isEmpty: Bool { nodes.isEmpty }

    public func contains(_ id: ID) -> Bool { nodes[id] != nil }

    public func parent(of id: ID) -> ID? {
        nodes[id]?.parentID.flatMap { nodes[$0] == nil ? nil : $0 }
    }

    /// The children of a node, oldest first; pass nil for the roots.
    public func children(of id: ID?) -> [ID] {
        (childrenByParent[id] ?? []).map(\.id)
    }

    /// The versions at a node's position: the node and its siblings, oldest first.
    public func siblings(of id: ID) -> [ID] {
        guard nodes[id] != nil else { return [] }
        return children(of: parent(of: id))
    }

    /// The leaf reached from `id` by always following the newest child.
    public func latestLeaf(from id: ID) -> ID {
        var current = id
        var visited: Set<ID> = [id]
        // Stops at a cycle, which only damaged data can contain.
        while let next = childrenByParent[current]?.last, visited.insert(next.id).inserted {
            current = next.id
        }
        return current
    }

    /// The newest leaf of the newest root: what a chat shows by default.
    public var defaultLeaf: ID? {
        childrenByParent[nil]?.last.map { latestLeaf(from: $0.id) }
    }

    /// The messages from the root to `leaf`, oldest first. A missing or nil
    /// leaf falls back to `defaultLeaf`. If `leaf` has children (it was
    /// chosen before newer messages were added), the path continues to the
    /// newest leaf below it.
    public func path(to leaf: ID?) -> [ID] {
        guard let start = leaf.flatMap({ nodes[$0] == nil ? nil : $0 }) ?? defaultLeaf else { return [] }
        var path: [ID] = []
        var visited: Set<ID> = []
        var current: ID? = latestLeaf(from: start)
        while let id = current, !visited.contains(id) {
            visited.insert(id)
            path.append(id)
            current = parent(of: id)
        }
        return path.reversed()
    }
}
