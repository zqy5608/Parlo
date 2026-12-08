import Foundation
import Testing
@testable import ParloKit

struct MessageTreeTests {
    /// u1 → a1 → u2 → a2, with a regenerated a1' (sibling of a1) and an
    /// edited u2' under a1 that has its own reply a3.
    private func sampleTree() -> MessageTree<String> {
        func node(_ id: String, _ parent: String?, _ time: Double) -> MessageTree<String>.Node {
            .init(id: id, parentID: parent, createdAt: Date(timeIntervalSince1970: time))
        }
        return MessageTree([
            node("u1", nil, 1),
            node("a1", "u1", 2),
            node("u2", "a1", 3),
            node("a2", "u2", 4),
            node("a1'", "u1", 5),
            node("u2'", "a1", 6),
            node("a3", "u2'", 7),
        ])
    }

    @Test func defaultPathFollowsNewestBranches() {
        #expect(sampleTree().path(to: nil) == ["u1", "a1'"])
    }

    @Test func pathToChosenLeaf() {
        let tree = sampleTree()
        #expect(tree.path(to: "a2") == ["u1", "a1", "u2", "a2"])
        #expect(tree.path(to: "a3") == ["u1", "a1", "u2'", "a3"])
    }

    @Test func pathExtendsPastAnInnerNode() {
        #expect(sampleTree().path(to: "a1") == ["u1", "a1", "u2'", "a3"])
    }

    @Test func siblingsAreVersionsInOrder() {
        let tree = sampleTree()
        #expect(tree.siblings(of: "a1'") == ["a1", "a1'"])
        #expect(tree.siblings(of: "u2") == ["u2", "u2'"])
        #expect(tree.siblings(of: "u1") == ["u1"])
        #expect(tree.siblings(of: "missing") == [])
    }

    @Test func latestLeafAndMissingParents() {
        let tree = sampleTree()
        #expect(tree.latestLeaf(from: "u2") == "a2")
        let orphaned = MessageTree([MessageTree<String>.Node(id: "x", parentID: "gone", createdAt: .now)])
        #expect(orphaned.path(to: nil) == ["x"])
        #expect(MessageTree<String>([]).path(to: nil).isEmpty)
    }

    @Test func survivesCycles() {
        let now = Date.now
        let tree = MessageTree([
            .init(id: "self", parentID: "self", createdAt: now),
            .init(id: "a", parentID: "b", createdAt: now),
            .init(id: "b", parentID: "a", createdAt: now.addingTimeInterval(1)),
        ])
        #expect(tree.children(of: nil) == ["self"])
        #expect(tree.path(to: "self") == ["self"])
        #expect(tree.latestLeaf(from: "a") != "")
        #expect(tree.path(to: "b").count <= 2)
    }
}
