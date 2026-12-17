#!/bin/bash
# Runs before every job the release Mac's runner picks up (ACTIONS_RUNNER_HOOK_JOB_STARTED); failing here fails
# the job before any of its steps run. The runner only takes the Mac launcher release, started by hand on main,
# so a pull request can never run its own code on this Mac, even if it edits a workflow to ask for this runner.
if [ "$GITHUB_REPOSITORY" != "futureport82/Releases" ] \
   || [ "$GITHUB_EVENT_NAME" != "workflow_dispatch" ] \
   || [ "$GITHUB_REF" != "refs/heads/main" ] \
   || [ "$GITHUB_WORKFLOW_REF" != "futureport82/Releases/.github/workflows/mac-launcher.yml@refs/heads/main" ]; then
    echo "The release Mac only runs the Mac launcher workflow, started by hand on main. Refusing this job." >&2
    exit 1
fi
