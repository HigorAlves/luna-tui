import Foundation
import LunaMachine
import Testing
@testable import Luna

/// A project's Jira tab picks its site, project and statuses from what the Harness knows; what was typed before stays.
struct JiraTabChoicesTests {
    typealias C = JiraTabChoices

    @Test func theSitesAreTheConnectedOnesAndASavedUnknownOneStays() {
        #expect(C.sites(["acme.atlassian.net", "home.atlassian.net"], saved: "home.atlassian.net").map(\.value) == ["acme.atlassian.net", "home.atlassian.net"])
        let kept = C.sites(["acme.atlassian.net"], saved: "old.atlassian.net")
        #expect(kept.map(\.value) == ["acme.atlassian.net", "old.atlassian.net"])
        #expect(kept.last?.known == false && kept.last?.label == "old.atlassian.net · not found on the Harness")
        #expect(C.sites(["acme.atlassian.net"], saved: nil).count == 1 && C.sites(["acme.atlassian.net"], saved: "").count == 1)
    }

    @Test func theProjectsAreThePickedSitesByKeyAndName() {
        let projects = [MachineJiraProject(site: "acme.atlassian.net", key: "PLAT", name: "Platform"), MachineJiraProject(site: "home.atlassian.net", key: "HOME", name: "Home"),
                        MachineJiraProject(site: "acme.atlassian.net", key: "APP", name: "App")]
        let picked = C.projects(projects, site: "acme.atlassian.net", saved: "PLAT")
        #expect(picked.map(\.value) == ["APP", "PLAT"] && picked.map(\.label) == ["APP — App", "PLAT — Platform"])
        #expect(C.projects(projects, site: "acme.atlassian.net", saved: "GONE").last == .init(value: "GONE", label: "GONE · not found on the Harness", known: false))
    }

    @Test func theStatusesAreTheProjectsOnceEach() {
        let statuses = [MachineJiraStatusName(name: "To Do", category: "new"), MachineJiraStatusName(name: "In Review"), MachineJiraStatusName(name: "To Do", category: "new")]
        #expect(C.statuses(statuses, saved: nil).map(\.value) == ["To Do", "In Review"])
        #expect(C.statuses(statuses, saved: "Shipped").last?.known == false)
    }

    @Test func aPickedProjectFillsTheJQLOnlyWhenItIsEmpty() {
        #expect(C.jql(afterPicking: "PLAT", current: nil) == "project = PLAT")
        #expect(C.jql(afterPicking: "PLAT", current: "  ") == "project = PLAT")
        #expect(C.jql(afterPicking: "PLAT", current: "project = PLAT AND labels = luna") == nil)
        #expect(C.jql(afterPicking: nil, current: nil) == nil)
    }

    @Test func alsoUsedByIsTheOtherReposOnTheSameSiteAndProject() {
        let maps = [MachineJiraRepoMap(repo: "github.com/o/app", site: "acme.atlassian.net", project: "PLAT"),
                    MachineJiraRepoMap(repo: "github.com/o/api", site: "acme.atlassian.net", project: "plat"),
                    MachineJiraRepoMap(repo: "github.com/o/web", site: "home.atlassian.net", project: "PLAT"),
                    MachineJiraRepoMap(repo: "github.com/o/cli", site: nil, project: nil)]
        let names = ["github.com/o/api": "Orchid backend"]
        #expect(C.alsoUsedBy(maps, repo: "github.com/o/app", site: "acme.atlassian.net", project: "PLAT", names: names) == ["Orchid backend"])
        // A repo with no project name of its own shows by its name on GitHub.
        #expect(C.alsoUsedBy(maps, repo: "github.com/o/app", site: "acme.atlassian.net", project: "PLAT", names: [:]) == ["api"])
        #expect(C.alsoUsedBy(maps, repo: "github.com/o/app", site: nil, project: "PLAT", names: [:]).isEmpty)
    }
}
