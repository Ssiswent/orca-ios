import Testing

@testable import OrcaCore

@Suite struct ProjectMembersTests {
  private let setups: JSONValue = [
    "setups": [
      ["repoId": "r1", "projectId": "remote", "hostId": "ssh:box"], ["repoId": "r1", "projectId": "p1", "hostId": "local"],
    ]
  ]
  private let projects: JSONValue = [
    "projects": [
      [
        "id": "p1",
        "members": [
          ["id": "m-api", "displayName": "api", "kind": "git", "defaultBaseBranch": "develop"],
          ["id": "m-docs", "displayName": "docs", "kind": "folder"],
          ["id": "m-web", "displayName": "web", "kind": "git", "sourcePath": "/code/web/"],
        ],
      ]
    ]
  ]

  @Test func listsGitMembersWithTheProjectsOwnFirst() throws {
    let repo = try #require(Repo(["id": "r1", "displayName": "web", "path": "/code/web"]))
    let members = ProjectMember.list(projects: projects, setups: setups, repo: repo)
    #expect(members.map(\.id) == ["m-web", "m-api"])
    #expect(members.map(\.isAnchor) == [true, false])
    // A repository the project doesn't hold has nothing to choose.
    let other = try #require(Repo(["id": "r1", "displayName": "web", "path": "/elsewhere"]))
    #expect(ProjectMember.list(projects: projects, setups: setups, repo: other).isEmpty)
    let unknown = try #require(Repo(["id": "r2", "displayName": "x", "path": "/code/web"]))
    #expect(ProjectMember.list(projects: projects, setups: setups, repo: unknown).isEmpty)
  }

  @Test func sendsOnlyWhatWasEdited() throws {
    let repo = try #require(Repo(["id": "r1", "displayName": "web", "path": "/code/web"]))
    var choices = ProjectMemberChoices(ProjectMember.list(projects: projects, setups: setups, repo: repo))
    let (web, api) = (choices.members[0], choices.members[1])
    #expect(choices.request(anchorHasBase: false) == nil)
    choices.include(web, false)
    #expect(choices.includes(web))
    choices.setBase(" main ", of: web)
    choices.setBase("next", of: api)
    #expect(choices.request(anchorHasBase: false)?.bases == ["m-web": "main", "m-api": "next"])
    #expect(choices.request(anchorHasBase: true)?.bases == ["m-api": "next"])
    choices.include(api, false)
    #expect(choices.count == 1)
    #expect(choices.request(anchorHasBase: false)?.ids == ["m-web"])
    #expect(choices.request(anchorHasBase: false)?.bases == ["m-web": "main"])
  }
}
