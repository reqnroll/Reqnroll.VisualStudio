# Releasing

This document describes how to make a release using GitHub Actions.  

There are two parts to making a release:

* [Prepare the release](#prepare-the-release)
* [Make the release](#make-the-release)

If you're making a major or minor release it is recommended to discuss it with the other contributors upfront (e.g. on Discord).

## Prepare the release

Anyone with permission to push to the `main` branch can prepare a release.

1. Add new information to `CHANGELOG.md`. Ideally the `CHANGELOG.md` should be up-to-date, but sometimes there will be accidental omissions when merging PRs.
    * Use `git log --format=format:"* %s (%an)" --reverse <last-version-tag>..HEAD` to list all commits since the last release.
    * Add changelog details under the `# [vNext]` heading; the release process will update this heading when it makes the release
1. Check & update contributors list (if applicable)
    * List recent contributors:
      ```
      git log --format=format:"%an <%ae>" --reverse <last-version-tag>..HEAD  | grep -vEi "(renovate|dependabot|Snyk)" | sort| uniq -i
      ```
    * Update contributors if necessary at the `Contributors of this release` part of the `# [vNext]` heading
1. The Visual Studio extension releases are versioned sequentially within a year, with the format `YYYY.SEQ.BUILD` (e.g. `2024.5.182`). In the beginning of the year, the year number must be updated and the sequence number has to be reset to `1`. When preparing the release you just need to double-check if the version is correct. You can find the current version number in the `Directory.Build.props` file.

## Make the release

Only people in group [release-managers](https://github.com/orgs/reqnroll/teams/release-managers) can make releases and only from the `main` branch.

### Making a preview release

Making preview releases are currently not supported, but each build contains a deploy target with the `vsix` installation file included. Installing those could be used to test preview versions.

### Making a production release

Production releases (or just releases) are intended to use for any users. Their version number does not contain a version suffix.

To release such a preview release, the following steps has to be done:

1. Open the CI workflow at GitHub: https://github.com/reqnroll/Reqnroll.VisualStudio/actions/workflows/ci.yml
1. Choose the "Run workflow" button to trigger the release with the following settings:
   * `deploy_packages`: checked
   * `is_production_release`: checked
   * `custom_version_suffix`: leave it empty
   * `custom_configuration`: leave it on default
1. `Release / Preflight` checks within a few minutes that the publishing tool works. If it fails, the run cancels itself before anything is published.
1. The CI workflow runs and ideally passes all core and testing jobs, but will stop for approval before running the `Release / Visual Studio Marketplace` job.
1. Make sure everything is OK. You can even download the packages to be published for a smoke test if necessary. 
1. If everything is fine, approve the deployment job. It publishes the package and waits until the Marketplace lists the version.
1. Approve again when `Release / Tag and update main` asks. That job tags the commit, creates the GitHub release and pushes a new commit with the updated version number and changelog header.

Do not merge anything into `main` until the run has finished: the last push is refused if `main` has moved.

## How publishing authenticates

The package is published with [trusted publishing](https://learn.microsoft.com/azure/devops/extend/publish/overview#publish-with-oidc-trusted-publishing), so no personal access token is stored. The publish job asks GitHub for an OIDC token, the Visual Studio Marketplace exchanges it for a credential that lasts a few minutes, and `VsixPublisher.exe` uploads with that credential.

The job does the exchange itself (`tools/MarketplaceOidc`) because `VsixPublisher.exe -oidc` sends it without an `api-version` and the Marketplace refuses it ([microsoft/vsmarketplace#2310](https://github.com/microsoft/vsmarketplace/issues/2310)).

`VsixPublisher.exe` comes from a pinned `Microsoft.VSSDK.BuildTools` package (`tools/VsixPublisher`), not from the runner's Visual Studio. To move to another version, change the version and hash there and run the `VsixPublisher check` workflow. That workflow only proves that the tool gets as far as the Marketplace's refusal of an invalid token, so watch the first release made with a new version.

### One-time setup

A member of the `Reqnroll` publisher creates the policy:

1. Sign in at <https://marketplace.visualstudio.com/manage>.
1. Open the **Reqnroll** publisher, then **Trusted Publishing** and **Create**.
1. Fill in the form:

   | Field | Value |
   | --- | --- |
   | Policy name | `VisualStudio release` (any name) |
   | Repository owner | `reqnroll` |
   | Repository | `Reqnroll.VisualStudio` |
   | Workflow | `ci.yml` |
   | Environment | `production_environment` |

The `production_environment` GitHub environment restricts publishing to `main` and requires an approval. It also holds `RELEASE_GIT_SSH_KEY`, which `Release / Tag and update main` uses.

### If a release job fails

Use **Re-run failed jobs** rather than starting a new run: a re-run publishes the package that was already built and tested, while a new run builds a new version.

| Symptom | What to do |
| --- | --- |
| Token exchange refused | Check the policy against the table above, and that `publisher` in `.marketplace/publishManifest.json` is `Reqnroll`. Then re-run the failed job. |
| "VS30063: You are not authorized" | The Marketplace refused the upload. Check the policy. If the pinned tool version was just changed, go back to the previous one. |
| `VsixPublisher.exe` fails for another reason | Download the VSIX from the run and upload it by hand at <https://marketplace.visualstudio.com/manage>. Then re-run the failed job, which finds the version listed and does not upload again. |
| The listing does not show the version after 30 minutes | Look at the publisher's management page, then re-run the failed job. |
| `Release / Tag and update main` fails | The package is already published. Make the tag, GitHub release, changelog roll and version bump by hand. |
