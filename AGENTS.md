# ICHOR update workflow

The maintainer coordinating an update owns the GitHub sync. Workers leave their changes for the coordinator to review.

For every ICHOR version, including patches, complete the following steps before reporting completion.

1. Run checks relevant to the change. Keep English documentation and the [changelog](CHANGELOG.md) aligned with the shipped version and behavior.
2. Review the diff and commit only the intended changes. Exclude private data, credentials, local captures, build products and unrelated work.
3. Confirm the destination is the public `Neky777/ichor` repository. Review everything for public distribution and push to `main` using a normal fast-forward push. Preserve repository visibility.
4. Verify the commit on GitHub's `main` and include its link in the handoff. Report any failed sync and identify changes that remain local.

For a joint release, sync ICHOR first. Pin the tested ICHOR commit in NEKYIA's build instructions before syncing NEKYIA. Verify both repositories.

Creating a GitHub Release or distributing binaries requires a separate request.
