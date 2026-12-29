# Reviews: behaviour

Reviews watches GitHub for the pull requests (PRs) that need you and shows them in the Reviews
panel, which has four tabs. For review has the PRs where someone has asked for your review, and My
PRs the ones you opened. Reviewed keeps other people's PRs that you've approved, commented on or
asked to change, which usually drop off your review requests once you've reviewed them, and Closed
keeps the ones of those that have merged or closed since, both until you clear them.

Huginn is Bifrost's reviewer: a Claude Code session with Bifrost's own instructions, and not a model
of its own. On your own PRs, Huginn can handle the review comments for you, fixing the code,
replying and resolving threads, and only asks you when a comment needs your decision. On other
people's PRs, Huginn writes a careful, adversarial review, but only after you click Review, and the
result stays on your Mac until you send it.

The point is to stop doing three things by hand: finding what needs you across many repositories,
starting Claude on it, and copying the results back to GitHub. Plain Swift code does the watching,
the queueing and every write to GitHub, and Huginn only does the work that needs judgement. A
review never starts without your click, so the token cost stays predictable.

## How it fits together

Bifrost polls GitHub through the GitHub CLI (`gh`) every two minutes by default, keeps what it
knows in `~/.bifrost/reviews`, and queues the work, running at most three Huginn sessions at a time
unless you change that in Settings. Each of
those PR sessions is an ordinary Claude Code background session that runs in a worktree of
Bifrost's own clone of the repository. It reads an input file and writes a result file, and that's
all it can do to the outside world: it never commits, never pushes and never calls GitHub. Bifrost
reads the result, checks it, and makes each commit, push and GitHub write itself.

Keeping every write in Bifrost's own code matters for two reasons. Each write is plain code with
tests, and a PR can contain text that tries to give Huginn instructions. Because Huginn has no way
to write to GitHub, such text can't make it post or push anything; at worst it can shape a result
file, which Bifrost checks before acting on it.

| Term | Meaning |
| --- | --- |
| Request session | The Huginn session that handles the comments on one of your PRs |
| Review session | The Huginn session that reviews someone else's PR |
| PR session | Either of the two |
| Thread | A review comment on a line of code, with its replies. GitHub can resolve a thread |
| Top-level comment | A review summary or a PR comment, which GitHub can't resolve |
| Trusted author | Someone whose `authorAssociation` on the repository is `OWNER`, `MEMBER` or `COLLABORATOR`, or Copilot. You're never a trusted author of comments on your own PR |
| Pending review | A GitHub review that hasn't been submitted, which only its author can see |
| Round | One run of a PR session on a set of threads and comments |

Reviews has failed, even if the code works, if any of these ever happens:

- Bifrost posts text on someone else's PR before you've seen it.
- Huginn and Copilot start a loop of automatic rounds on one PR.
- Bifrost changes one of your own checkouts, for example in `~/Developer`.
- Bifrost spends tokens without a clear cause, such as a review you didn't click, or a round for a
  comment it has already handled.
- Huginn acts on a comment from someone outside the repository.
- Bifrost accepts a workspace trust prompt for you.

## Safety

Everything Reviews does to GitHub or to a git repository goes through a small set of closed types,
so the safety rules are part of the types and no feature has to remember them on its own. A
GitHub call is either a read or one case of a fixed list of writes, a git run is one case of a fixed
list of commands, and a commit only ever holds files that pass the file rules. On top of that, the
forbidden-construct check (`scripts/check_forbidden.py`) stops any other code from naming a GitHub
write, building its own push or making its own `gh` or `git` process. The types are in
`BifrostReviews/Model/GitHub/`, `Model/Git/`, `Services/GitHub/GHRunner.swift` and
`Services/Git/`.

### Reaching GitHub

There are exactly two ways to reach GitHub, both behind the `GitHubAccess` protocol: `GHRunner`,
which runs `gh`, and `FakeGitHub`, which the tests use instead.

- A read is a `GitHubQuery`, a GraphQL query with its variables. If any word in the query text is
  `mutation`, in any case, the runner refuses it before `gh` starts, so a read can never change
  anything. The fake refuses it the same way.
- A job log is one more read, `GET repos/<owner>/<repo>/actions/jobs/<id>/logs`, which the CI
  round uses, and so does the window for a job that names no failed step. For one that does, the
  window reads the job itself and only that step's log, `.../steps/<step>/logs`
  (`OpenPRReader.log`).
- A write is one case of `GitHubWrite`, and nothing else can write. The table below lists them all.
  Only the merge sheet's write merges a PR, and only after your click there and a fresh read of the
  PR (see "Merging"). Update branch has GitHub merge the target into your branch, also after
  your click and a fresh read (see "Updating a branch"), and nothing can make it rebase. No case
  turns on auto-merge, queues a merge, merges any other branch, reverts, dismisses, unresolves,
  closes or reopens a PR, makes one a draft, edits a PR or a branch, or edits, hides or deletes
  anyone else's comment or review. Of your own, you can edit or delete a comment in a conversation
  (see "Small changes of your own").
- No case adds to a pending review, changes one or submits one, and none leaves a new one behind:
  every review Bifrost makes has its event in the same write. So what Huginn finds in a review
  round can't reach GitHub before you send it.
- Every value goes in a variable of the JSON body that `gh` reads on stdin, never in the text of a
  mutation and never in the command line. The event of an approval or a review is fixed in the
  text of its mutation, so no value can turn a comment into an approval.
- An approval, a review, a merge, an update of a branch, the delete of a draft, Ready for review,
  and the edit or the delete of a comment need a `UserClick`. Only the buttons of the Reviews panels
  and Approve in the row menu make one, so nothing in the background can do any of them. A re-run
  needs one too, or the consent of "Fix failed checks automatically" (`RerunLeave`).

| Write | What it does | On GitHub | Needs a click |
| --- | --- | --- | --- |
| `replyToThread` | Replies to a thread on your PR | `addPullRequestReviewThreadReply` | No |
| `resolveThread` | Resolves a thread on your PR | `resolveReviewThread` | No |
| `addPRComment` | Answers a top-level comment on your PR | `addComment` | No |
| `requestReviews` | Asks a reviewer for a new review, keeping the other requests | `requestReviews` with `union: true` | No |
| `createSignedCommit` | Commits a fix that GitHub signs, only if the branch head is still the one the round started from | `createCommitOnBranch` with `expectedHeadOid` | No |
| `rerunFailedJobs` | Re-runs the failed jobs of one workflow run | `POST repos/<owner>/<repo>/actions/runs/<id>/rerun-failed-jobs` | Yes, or the CI consent for a CI round |
| `approveCommit` | Approves the reviewed commit with no text | `addPullRequestReview`, event `APPROVE` | Yes |
| `reviewCommit` | Posts your review of the reviewed commit, with the text and the line comments you chose, in one write | `addPullRequestReview`, event `APPROVE`, `COMMENT` or `REQUEST_CHANGES` fixed in the text, with `body` and `threads` | Yes |
| `mergePR` | Merges your PR with the method you picked and GitHub's default commit message, apart from what you changed of it on the sheet, after a fresh read shows it still ready, and only if its head is still the one the row showed | `mergePullRequest` with `mergeMethod` and `expectedHeadOid`, and `commitHeadline` or `commitBody` only for a part you changed | Yes |
| `updateBranch` | Merges the newest commit of the target into your PR's branch, only if that branch still has the commit that was on the screen | `updatePullRequestBranch` with `expectedHeadOid`, and `updateMethod: MERGE` fixed in the text | Yes |
| `readyForReview` | Makes your draft PR ready for review | `markPullRequestReadyForReview` | Yes |
| `editComment` | Gives a comment of yours in a conversation another text, after a fresh read shows it still says what was on the screen | `updatePullRequestReviewComment` | Yes |
| `deleteComment` | Deletes a comment of yours in a conversation, after the same read | `deletePullRequestReviewComment` | Yes |

`gh` always runs in the Reviews folder, `~/.bifrost/reviews`, and never in a clone or a worktree,
because a PR's branch can hold a git config and `gh` reads the config of the folder it runs in. It
gets the same environment as the Claude runs (your login shell's `PATH`) plus
`GH_PROMPT_DISABLED=1`, `GH_NO_UPDATE_NOTIFIER=1` and `GH_HOST=github.com`, as every link and clone
is for github.com and a `GH_HOST` of your own would send the reads and writes to another server.
Bifrost never reads a token itself; `gh` uses its own login.

| Limit | Value |
| --- | --- |
| Time for one `gh` call | 30 seconds, 120 seconds for a signed commit, which can carry 4 MiB of files, or 60 seconds for the read of a job log |
| Output of one call | 16 MiB |
| Error line | The first line of `gh`'s error, without hidden characters, at most 200 characters |

When a call fails, the error says why in plain words, and for a write it also says whether GitHub
might have made the change anyway. Bifrost never sends such a write again by itself; it checks
GitHub first.

| Error | When | Could a write have happened? |
| --- | --- | --- |
| Not installed | `gh` didn't start. The text says to install it and to log in with `gh auth login -s workflow` | No |
| Not logged in | Exit code 4, or an error that tells you to run `gh auth login`. The text says to run `gh auth login -s workflow` | No |
| Not sent | Bifrost held back a read that contained a mutation | No |
| Refused | GitHub answered and the answer proves nothing changed: an HTTP 4xx status, or GraphQL errors with no result and no sign that GitHub stopped part way | No |
| Timed out | `gh` didn't finish within its time limit | Yes |
| Bad answer | The answer was over the output limit | Yes |
| Unknown outcome | Anything else, such as a network error, an HTTP 5xx status, a signal, a stop, GraphQL errors next to a result, or an error saying GitHub timed out or something went wrong | Yes |

GitHub can answer a query with data and errors together, and `gh` then exits with an error code. A
read keeps such an answer, so a poll can keep the PRs it did get. A write never does, even when
`gh` exits cleanly: its errors make it a refusal or an unknown outcome by the rules above. Errors
next to a result mean the write ran and something after it failed, and GitHub's own timeout error
can come after a write completed, so neither counts as proof that nothing changed.

### The workflow scope

GitHub refuses a push that changes a file below `.github/workflows` unless the login has the
`workflow` scope. A conflict round is the usual case: the merge of the base branch brings in the
base's change of a workflow file, so the merge commit changes it too. When the `gh` login has no
such scope, the push fails and the round with it.

Bifrost reads the scopes of the login with one closed read, `gh api --include user`, and takes the
names from the `X-OAuth-Scopes` header (`GitHubScopes`). It keeps only those names, never a token. A
login with no such header, which is the case for a fine-grained token or a GitHub App token, has
unknown scopes, and Bifrost then warns about nothing. It reads the scopes once when Reviews first
starts in a run of the app, again at each Refresh click, and again when you turn on one of the four
settings that work on your own pull requests by themselves (see "Settings > Pull requests"). The
confirm opens at once with the last answer Bifrost knows, and the hint under the row follows the new
read. A read that fails keeps the last answer, and with none yet the next good poll reads again.

When the scopes are known and have no `workflow`, those four rows show a hint while their setting
is on, and the confirm of their turn-on has the same text:

> Your GitHub login can't push changes to workflow files, so a merge or fix that touches one will
> fail. Run gh auth refresh -h github.com -s workflow in a terminal to allow it.

A push that GitHub refuses for this reason, whether from the `[remote rejected]` line of `git push`
or from the error of a signed commit, names the words "workflow" and "scope" in its line
(`PushRefusal.server`). Bifrost looks for the words before it cuts the line to 200 characters. The
row then says what to run, in place of the hint about a protected branch. A fix commit of a request
or CI round can't hold a workflow file in the first place (see "What a fix commit can hold"), but if
GitHub still refuses a CI fix for this reason, the CI question says "GitHub refused Huginn's fix
because it changes a workflow file and your GitHub login can't push workflow changes, so run gh auth
refresh -h github.com -s workflow in a terminal. Tell Huginn what to try next, or fix it
yourself." The line itself goes to the Event log.

A held change is the one kind of commit that can hold a workflow file, and only Apply on its card
pushes it (see "Applying a proposal" under "The push and the writes"). When the scopes are known
and have no `workflow`, its card says what to run and keeps Apply on, since the scopes it went by
can be old. Apply then reads them once more, and if they still have no `workflow` it leaves the
change alone before it reads the PR or runs any git. If the scopes are unknown and GitHub refuses
the push for this reason, the Apply ends the same way, with nothing pushed or posted. Either way
the PR's row keeps the same text as its tip.

### Running git

`RepoGit` runs only the cases of `GitCommand`: clone, fetch, adding a worktree and moving it to
another commit (`checkout`), `reset --mixed`, status, add (for a fix commit or a held one) and
commit, a merge through `merge-tree` (which can also list just the names of the conflicted files)
and `commit-tree`, `write-tree` for the merge of a conflict round, `update-ref` and `for-each-ref`
for Bifrost's own refs, `checkout-index` to finish a delete that stopped, a handful of reads
(`rev-parse`, `cat-file`, `config --get-all`, `remote get-url`, `ls-files --stage`, `ls-tree`,
`check-attr`, `hash-object`, `diff` of two commits or of some paths of them, `merge-base
--is-ancestor`, `rev-list`, `var` and `version`), `maintenance run` and the push. The review window
reads the clone with a few more, a `diff` of its own and `grep` among them, and [The diff of a pull
request](review-diff.md) says what they're for.

A fetch moves only Bifrost's own refs of that PR. The clone's `origin/main` and the like stay as the
clone made them, since two rounds of one repository can fetch at once, and git fails the second one
that wants to move the same branch. The last look before an approval can come while a round of the
same PR fetches, so it has refs of its own, `refs/bifrost/approval/<number>/head` and `target`.

A held commit is a change that a request session keeps back for you, and it waits unpushed in the
PR's clone under `refs/bifrost/held/<number>/<commit>` until you apply it. Bifrost keeps that ref
with `update-ref --no-deref <ref> <commit>` and drops it with `update-ref --no-deref -d <ref>
<commit>`, so git never follows a symbolic ref and a drop only deletes a ref that still points at
its commit. `for-each-ref --format=%(objectname) %(refname) refs/bifrost/held/<number>/` lists the
held refs of one PR. `refs/bifrost/placed/<number>/<commit>` names each commit where Bifrost put a
PR's worktree, or a fix it pushed from there, or a held change that lost its ref, such as a CI fix
you dismissed. It's how Bifrost knows a commit of its own from one of yours after a rebase.
`refs/bifrost/saved/<id>/<commit>` keeps a commit of yours from a copy that's finished (see "When a
copy is finished"). None of these reaches GitHub, and a ref name is built only from the PR number,
the ID of a saved copy and a commit ID, so it can't read as an option.

The commit of a review you send gets a ref the same way, `refs/bifrost/seen/<number>/<commit>`. A
fetch writes over Bifrost's one ref for a PR, so after a force-push nothing else would name the old
head, and a comparison with your last review needs it. The merge bases of that moment are ancestors
of the commit, so they stay with it, also when the target was rewritten. Bifrost makes the ref once
GitHub has the review, for an approval from the row too, so nothing waits for it and a click that
was refused, cancelled or cut off leaves none. If it can't be made, for example on a full disk or
because Bifrost quit in that moment, the comparison shows everything. For a review from the Review
panel, the read that finds it at the next start makes the ref after all, unless a later review of
yours is there. Git either writes the whole
ref or none, and if the clone no longer has the commit, git asks GitHub for it by its ID.

A new ref takes the older ones of that PR along. Each time Reviews starts, it also drops the refs of
every PR that has nothing saved any more (see "What's saved of your review"), but not of one whose
file Bifrost couldn't read, and Remove all copies takes them all. The comparison with your last
review goes by the commit, so only that tidying up reads the refs. A ref only keeps a commit around
and doesn't say that you reviewed it, as that's for your review on GitHub to say. None of Bifrost's
own pushes sends a private ref, and nor does a plain `git push`, but somebody who mirrors the clone
by hand (`git push --mirror`) sends all of them too.

Each command also runs at a place, a `GitPlace`, and the place pins the repository that git uses.
Bifrost works out every path from the Reviews folders and never reads it from a `.git` file,
because a request session can write the `.git` file of its worktree. If git followed that file, a
session could hand Bifrost's git its own repository, with a `core.worktree` that points at one of
your checkouts or a filter that runs a program, and a missing file would send git looking in the
folders above for any repository it could find.

| Place | What git gets | What runs there |
| --- | --- | --- |
| A new clone | Nothing extra: `git clone` makes its repository in the empty folder it runs in | Only the clone |
| The clone | `--git-dir=<clone>/.git`, in the clone folder | Everything except the commands that need a work tree, because the clone folder also holds the worktrees and the input folders |
| A PR's worktree | `--git-dir=<clone>/.git/worktrees/<number>` and `--work-tree=<worktree>`, in the worktree | Everything except the clone |
| A finished copy | `--git-dir=<clone>/.git/worktrees/<id>` and `--work-tree=<the copy>`, in the copy | The looks at it, and putting back what a stopped delete took |

Before any command in a worktree, Bifrost checks that the worktree really belongs to the clone: the
worktree's admin folder in the clone (its `gitdir` file) has to name that same worktree. If it
doesn't, git doesn't run. The admin folder sits inside the clone's own `.git` folder, which a
session can't write.

Submodules get the same care, because a session can write the folder of a submodule too, and git
runs a submodule's own status inside that folder, with whatever config and filters the session put
there. So `status` and the `diff` of a round pass `--ignore-submodules=all`, `reset` and `checkout`
pass `--no-recurse-submodules`, and Bifrost never adds or commits in a worktree whose index or head
holds a submodule: a commit with nothing staged would look inside it. A review round still works on
such a repository; only a fix commit is refused.

The submodule check lists the whole index and the whole tree of the head, so it runs once for each
commit. Its result is a proof that the add uses. The commit lists only the index again, because the
add changed it. These two listings may be larger than other output, so they have a larger limit.

Every command gets these config items:

| Item | Why |
| --- | --- |
| `core.hooksPath=/dev/null` | A repository can't run a hook |
| `core.fsmonitor=false` | A repository can't run a file monitor |
| `core.quotePath=false` | Paths come out exactly as they are |
| `credential.helper=` then `credential.helper=!gh auth git-credential` | `gh` gives the credentials, and no other helper runs |
| `advice.detachedHead=false` | No advice text in the output |
| `core.symlinks=false` | A link in a PR becomes a plain file holding the link text, so a session can't follow it out of the worktree |
| `submodule.recurse=false` | git never goes into a submodule |
| `maintenance.auto=false` | git starts no tidying of its own in the background, as that would go on after a quit |

Every command also gets `core.askPass=`, `protocol.ssh.allow=never`, `protocol.allow=never` and
`protocol.https.allow=always`, so git can't show a password prompt, use an SSH key, or talk to a
remote over anything but https (an address of another kind can run a program). That includes the
commands that don't look like network ones, because Bifrost's clones are partial: a checkout, a
reset, a diff or a merge can download a file from GitHub when it needs one.

Many people have a git config that sends all of GitHub to SSH (`url.git@github.com:.insteadOf`),
which would then refuse every command. git goes by the rule with the longest match, so each command
also gets one for the whole address of its repository that leaves that address as it is
(`url.<address>.insteadOf=<address>`, and the same with `pushInsteadOf`).

Only the pin of the place, the limit of a stalled download (below) and the fixed command come after
these items. The app adds nothing else. A test home, which has no git config of your own, can add
only two closed values, and they go before the safe items, so they can never undo one: a commit
identity (a name and an email with no control or hidden characters) and
`protocol.file.allow=always`, so its source repositories can be local folders. The second one exists
only in a Debug build, so a Release build can never reach a local remote.

git runs with no `GIT_` variable except `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_NOSYSTEM`, because the
others can point it at another repository, index, object folder, config or set of programs, and with
`GIT_TERMINAL_PROMPT=0`, `GIT_LFS_SKIP_SMUDGE=1` and `GCM_INTERACTIVE=never`. A command gets 120
seconds. One that can download a lot (`GitCommand.downloads`: a fetch, a checkout, and the diffs and
merges of a round) gets 900, and a clone gets an hour, as a big repository on a slow line can need
that. A download that has stalled ends after a minute with nothing coming in. A command gets at most
16 MiB of output. When one runs out of time, or Bifrost stops it, git gets a terminate signal first,
so it can remove its lock files, and a kill a second later if it's still running, and so does
everything it started. After a stop, Bifrost waits until git has really ended.

A git that was killed all the same, in a power cut say, can leave a lock file, and every later git
would wait for its owner. So before Bifrost's first command in a clone after each start, the lock
files in its `.git` that are older than a minute go (`StaleLocks`). A newer one can be a git of your
own.

git tidies a clone when Bifrost asks it to (`git maintenance run --auto`), at most once a day for
each clone and one clone at a time, after a poll. A clone that somebody waits for, a removal and a
quit all stop it.

What a failed git said is the first line that starts with `fatal:` or `error:`, as a warning can
come before it, and the first line of all when there's none.

The push has exactly one form, `push --porcelain --no-follow-tags --recurse-submodules=no origin
<commit>:refs/heads/<branch>`, after `-c push.gpgSign=false`. A branch name is checked before it
gets there: it must be a name that `git check-ref-format --branch` accepts, and it can't start with
`-`, `+` or `:` or be `HEAD` or `@`. So a push can only ever move one branch forward to one commit;
it can't force, delete or touch another ref.

- Nothing signs. `commit` and `commit-tree` pass `--no-gpg-sign` and the push turns off
  `push.gpgSign`, because a key can need a passphrase and a round never waits for a person. A signed
  fix goes through `createSignedCommit` instead, which GitHub signs.
- No command uses force, and none deletes a copy of a PR. Bifrost moves or deletes a finished copy
  itself, once it has looked for anything of yours in it (see "When a copy is finished"). It never
  runs `worktree prune`, as a record can hold the last name of a commit of yours.
- Each list of paths comes after `--`, with literal pathspecs, so a path is never read as an option
  or as a pattern. Any other text that isn't an ID, or a ref name that Bifrost builds from a PR
  number, comes after `--end-of-options`.
- `git add` never runs with no paths, because that adds every change in the worktree, and never with
  a path that the file rules below refuse for that kind of commit. A held add goes through the same
  submodule check as a fix's add. `commit-tree` only takes a full object ID as its tree.

### What a fix commit can hold

A path in a fix commit has to pass `CommitFileRule` first. Each comparison ignores case, because
the default APFS volume does, and ignores characters that show nothing (such as a zero-width
space), because git and the file system can drop them.

| Refused | Because |
| --- | --- |
| An empty or absolute path, or one with a part that's `..`, `.`, empty or starts with `-` | It could point outside the worktree or read as an option |
| A path with a `.git` part | It would write into a repository's own files |
| A path in `.github/workflows/` or `.github/actions/` at the root | GitHub runs these files |
| A path with a `.claude` part at any depth | Claude Code reads its settings from these folders |
| `.gitmodules` at the root | It holds the addresses of the submodules, which is code that runs elsewhere |

A held commit follows the same rules with one exception: it can hold files in `.github/workflows/`
and `.github/actions/`. It only reaches GitHub when you click Apply on its card, so a workflow
change never goes out without you seeing it, while a round's own fix commit can't touch them.
Everything else here, the checks below included, applies to a held commit as it does to a fix.

`CommitFileCheck` then looks at the index and the files themselves. It refuses any commit in a
worktree whose index or head holds a submodule, for the reason above. It refuses a path that names
a folder, because `git add -A` of a folder adds or deletes every file below it, workflows and
`.claude` files included. It also refuses a submodule, a path that the commit's head holds as a
link, a symbolic link, a path reached through a folder that's a link, anything that isn't a regular
file, a file with more than one hard link, a file over 1 MiB, and a file with a `filter` attribute,
because `git add` would run the filter's program. A file that isn't there is a delete, so it has to
be exactly one entry of the index, and only the path rule and the index apply to it. If git or the
file system can't answer, the check refuses. A path inside a submodule never reaches the index, and
`git add` refuses it on its own. The files of a signed commit can add up to 4 MiB at most.

### Merging the base branch

When one of your PRs conflicts with its base branch, Bifrost can merge the base into the PR's
branch and let Huginn resolve the conflicts. It only ever merges, never rebases, so nothing that's
already on the branch gets rewritten and the push stays a plain fast-forward. Bifrost runs every git
command of the merge itself, in two steps either side of Huginn's turn (`ConflictMerge` in
`BifrostReviews/Services`).

A poll only starts a conflict round by itself when GitHub says the PR conflicts, the PR isn't from a
fork or in the ignore list, "Resolve merge conflicts automatically" is on and you confirmed it in
this app, nothing else is going on with the PR, and Bifrost hasn't already tried this exact pair of
head and base commits (`ConflictRule` in `BifrostReviews/Model/Conflict`). Nothing else going on
means no round of any kind running or waiting in the queue, no own request of yours running, no
unsent writes, and none of your own work waiting for you: changes in the worktree that no round
made, or an own request that Bifrost didn't commit or push. A conflict round moves the worktree, so
it never starts on top of that work. Because each pair gets one attempt, a failure stays on the row
until the branch or its base moves. Once a merge was made for a head, no new one starts by itself on
that head, wherever the base goes (see "A fix that was taken off"). A poll that doesn't give both
commits starts nothing, since there would be no pair to remember.

A round that ends with nothing to show doesn't spend the pair: the PR closed, GitHub no longer
sees the conflict, the head moved, or the setting went off. The poll that started it can be a
minute old, so the same pair would start the same round at every poll. Bifrost keeps that pair in
memory and skips it for 15 minutes, unless the setting is off. A new head or base, and Resolve
conflicts, never wait. A person using Huginn's session when the round reaches its turn also leaves
the pair untried, and the next poll after the session is free starts the round. Resolve conflicts
shows the reason in that case instead.

First, Bifrost merges in its clone with `merge-tree`, which needs no worktree and runs no hook, and
reads the list of conflicted files. git works out the merge bases itself, so when the two branches
have more than one (each merged the other at some point, which stacked PRs can cause), it merges
them first, just as `git merge` and GitHub do, and finds the same conflicts. If the merge comes out
clean, GitHub most likely hasn't caught up with the branch yet, so nothing starts.

A file that the branch's own `.gitattributes` gives `merge=union` gets the lines of both sides, as
`git merge` does it. When some of the conflicted files have it, Bifrost merges once more with a list
of just those files, so nothing else in your git config, such as a merge program of your own, has a
say in it. If that leaves no conflict, git has finished the merge, and it goes on without a session
as a resolved one. A git too old to read the attributes of a commit (before 2.40) leaves such a file
to the session like any other.

Each file that still has a conflict has to be one Huginn can safely work on:

| Refused | Because |
| --- | --- |
| A path that the rules of a fix commit refuse, such as a workflow | Bifrost would never commit it |
| More than 50 conflicted files | That's too many for one round |
| A conflict that isn't a plain text change: a file one side deleted or renamed, a binary file, a link, a submodule, a file over 1 MiB, or any file without conflict markers | Huginn can only resolve conflicts in text |

Bifrost then keeps the merge, markers and all, as a commit whose parents are the PR's head and the
base, and the worktree moves to it, so Huginn edits the conflicted files in place. Before Huginn
starts, the conflicted files also go through the checks of a fix commit as they stand. A file with
a `filter` attribute, or a repository with a submodule, would fail those checks after every turn,
so the round stops there and asks you to resolve the conflicts yourself.

Huginn's turn runs in the PR's request session, the same one that works through its review comments,
with the prompt `/bifrost-resolve-conflicts bifrost-input=<input file>`. The round's files sit in
the PR's round folder, each named with the round's token as a request round's are. The input file
(`ConflictInput`) holds the token, the PR, the head, the base tip that Bifrost fetched, their merge
base and the conflicted files, plus the paths of two diffs of just those files, one for each side
since the merge base (left out when it's over 3 MiB, and Huginn then reads the changes with git),
and the path of the PR's own request file, the same one a request round's input names. It has no PR
description and no comments, and it never lists more than 50 files. Because the conflict skill's
Bifrost mode carries the same rules for a request you type between rounds as the resolve-comments
one, an own request works the same way when the last round, or the only one so far, was a conflict
round. A request you type while a conflict round runs waits, though: the worktree then holds the
merge, which isn't on GitHub yet, and any change to a conflicted file would go into the merge
commit. Huginn finishes the round, changes nothing for the request, writes no own request file, and
tells you to send the request again once the round is finished. It also checks the subject of the
worktree's commit before any request, so a request that arrives after the turn but before the round
is finished waits too.

The skill's Bifrost mode lets Huginn edit only the conflicted files, in place, keeping the intent of
both sides and removing every marker line that git added, while any line that was already in the
file, such as the `=======` under a heading, stays. Huginn uses the shell only to read git (`git
log`, `git show`, `git diff`) and to run checks that write nothing outside the files git ignores: it
never stages, commits, merges, checks out, resets or stashes, and it never touches a workflow,
`.claude` or `.gitmodules`. It never deletes a file, since a conflict where one side deleted the
file never reaches it. When the merge breaks code in a file without conflicts, which Huginn may not
change, or when it isn't sure, it gives up with a one-line reason that the row shows.

The result file says `resolved`, listing every conflicted file exactly once, or `needs-you`, with a
reason of 1 to 300 characters on one line and no control or text-direction characters. Like a
request round's result, it has to give back the PR, the head, the base and the round's token, it
may hold no other field, and one broken rule refuses the whole file (`ConflictResult`). A good
result only means Huginn says it's done: Bifrost still checks the merge itself, as below.

After Huginn's turn, Bifrost makes the merge commit. The merge Huginn worked on has to be the merge
of the head and the base that the commit gets as parents, so a push to the branch in the meantime
can't be undone by a merge of the older head. The worktree may differ from the merge only in the
conflicted files, so any other change, a new file included, stops the commit. The conflicted
files then pass the same checks as the files of a fix commit, `git add` takes just those paths,
`write-tree` turns the index into a tree, and `commit-tree` makes the commit, "Merge <base> into
<branch>", with the head and the base as its parents. It's never signed, even with Sign commits
through GitHub on, because the write that GitHub signs makes a commit with one parent and can't
record a merge.

Huginn's session stays open after its turn, so Bifrost checks the made commit once more, from git's
own objects rather than the worktree. It has to be unsigned, have the head and the base as its
parents, differ from the merge Huginn started from only in the conflicted files, keep each of them a
plain or executable file of at most 1 MiB, and hold no conflict markers that the merge added. A line
that starts with seven or more `<`, `>` or `|` counts as a marker line, and so does a line of
exactly seven `=`, the line git puts between the two sides. Such lines can be in a file for other
reasons, such as the underline of a heading in a README, so a file only fails when it has more
marker lines than the PR's version and the base's version of it each have. Both can have added a
heading of their own, so for the `=` lines it's what the two have together, less the ones that their
merge base had already. A merge that keeps both sides with the `=` line still between them fails,
and a heading that was already there stays. A conflicted file that's missing from the made commit
fails it too: no delete conflict ever reaches Huginn, so a missing file can only be a mistake, and
the merge must not drop a file that both sides keep.

The push goes through `Pusher`, like a fix, with two differences: the commit must have exactly the
head and the base as its parents, and a branch that gained new commits since the round read it gets
nothing at all, not even a merge, because the new head is a new conflict to look at. The texts of a
failed merge are in `ConflictFailure` (`BifrostReviews/Model/Conflict/`), and `ConflictMergeTests`
runs real git against a local repository that stands in for GitHub.

Each end leaves the copy on a commit that GitHub has, and the person's work stays:

- A push that went moves the copy to the merge. Right after the session the files are there already,
  so Bifrost moves only HEAD and the index, also while a person uses the session or has a change in
  there. That way the copy isn't left on the commit with the markers.
- A merge that waits for you is kept under a held ref, and the copy goes back to the PR's head. When
  you push it later, the copy moves to it like to any other new head.
- At the end of every turn, only the conflicted files count as the round's. A file of yours that
  changed during the turn stays, the round stops with Requires attention, and nothing deletes the
  file.
- A turn that runs out of time after Huginn edited a conflicted file counts those edits as the
  round's, because the round made them on its own merge commit, and the copy goes back to the head.
  A change to any other file stays, so the copy stays as it is and the next round stops for you.
- A round that was posting when Bifrost quit first looks at the branch. A merge that's already
  there counts as pushed even when the setting is off now.
- A pushed merge clears an old reason on the row, because the round proved the copy clean.
- A failure that has no pair to mark, such as Resolve conflicts with no base commit and a failed
  read, writes a line in the Event log.

### IDs

The values that a write or a git command takes are checked types, made only from text that can't
change the target:

- A PR key comes only from an address of the exact form
  `https://github.com/<owner>/<repo>/pull/<n>` (no other host, scheme, port, path, query or
  fragment) or from a key of `state.json`, `Owner/Repo#n`. The number has 1 to 10 digits and no
  leading zero. The key keeps GitHub's spelling, but two spellings that differ only in case are the
  same PR, because GitHub names have no case. It's stored as its text.
- A commit ID is a full ID of 40 or 64 lower-case hex characters. The short form in "Fixed by"
  replies is its first seven.
- A node ID has the form of a GitHub node ID: up to 100 letters, digits, `_` or `-`, with at
  most two `=` at the end.
- A repository name is stored as `owner/name` in GitHub's spelling.

### The forbidden rules

The forbidden-construct check runs on every check of the code. Three of the Reviews rules read only
the text inside string literals, because that's where GitHub and git words live, and three read the
code.

| Rule | Where | Fails on |
| --- | --- | --- |
| `github-write` | String text in the package sources, the test support included | A mutation that Bifrost may send, or the word `mutation`, outside `GitHubWrite.swift` and `GitHubQuery.swift`; and in `BifrostReviews` and `BifrostReviewsUI`, a whole literal that's a flag of a write through `gh api` (`-X`, `--method`, `-f`, `-F`, `--field`, `--raw-field`, `--input`, or `-f` and `-F` with their value, as in `-fbody=x`) outside the same two files |
| `github-never` | String text in the package sources, the test support included | A mutation that merges in another way than the Merge button and Update branch (auto-merge, the merge queue, a branch merge or a revert), dismisses, unresolves, closes, reopens, makes a PR a draft again or edits (for example `enablePullRequestAutoMerge`, `enqueuePullRequest`, `mergeBranch`, `revertPullRequest`, `unresolveReviewThread`, `deleteRef`), and `updateMethod` with anything but `MERGE`, anywhere |
| `git-push` | Whole string literals in `BifrostReviews` and `BifrostReviewsUI` | The literal `"push"` outside `GitCommand.swift`, and anywhere a literal that starts with `--force`, `--mirror` or `alias.`, or is `send-pack` or `http-push` |
| `user-click` | Code outside `BifrostReviewsUI/UI/` and the tests, also over several lines | Making a `UserClick` (a call, `.init`, `.self.init`, a declaration, an array or a return that makes one with `.init()`, or `click: .init()`), and a parameter of type `UserClick` whose label isn't `click`, so every call shows the label the rule reads |
| `reviews-process` | Code in `BifrostReviews` | Making a `Command` outside `GHRunner.swift` and `RepoGit.swift` |
| `trust-run` | Code outside `BifrostReviews` and the tests, also over several lines | A call of `TrustRuns.check(`, so only Reviews can start `claude` in a review clone. `StartTrust.swift` may call `TrustRuns.check(refused:)`, for the folder of a New session that `claude` just refused, and no other form |

Whole words and whole literals keep the rules exact: a friendly text such as "Bifrost won't push
to this branch" isn't the literal `"push"`, `alias.isEmpty` is code rather than a string, and a
test name such as `createRefusesAFileAtTheFolderPath` is code too. The string rules read the text a
literal actually makes, so an escape such as `\u{6D}` counts as the letter it stands for, and a
backslash at the end of a line of a multi-line string joins the two lines. The test folders are
out of scope, so a test can name the writes it checks.

## The GitHub data

Each poll asks GitHub for everything in one call, a single GraphQL query (`PollQuery`) that `gh`
sends through the same read path as every other read. The query has four searches, written as
variables so nothing changes the query text: the open pull requests that ask for your review (`is:pr
is:open review-requested:@me -author:@me archived:false`, so one of your own that a team of yours is
asked to review is only in My PRs), the open ones you wrote (`is:pr is:open author:@me
archived:false`), and for Reviewed and Closed the open and the closed PRs of other people that
you've reviewed (`is:pr is:open reviewed-by:@me -author:@me archived:false sort:updated-desc`, and
the same with `is:closed`). The answer comes back as a `PollAnswer`, which `GitHubClient.poll` reads
off the main thread, so a busy account never stalls the app. The two searches for the PRs you've
reviewed add about two points of GitHub's GraphQL rate limit to each poll, and the last change of
each PR's target branch about one more.

A search gives at most 50 PRs, and each list inside a PR has a limit too. When GitHub has more, the
list is marked cut, so the rows know that a missing PR may only be on the next page. A list that
the answer lacks, or that has the wrong form, counts as cut too, and so does a list whose `nodes`
or `pageInfo` Bifrost can't read (GitHub sends `nodes: null` when it fails to list them), because
it may be missing items rather than empty. A field of the wrong form in one PR reads as missing
without dropping the PR.

| What | How many | Marked cut as |
| --- | --- | --- |
| PRs of the For review and My PRs searches | The first 50 | `toReviewCut`, `mineCut` |
| Open PRs you've reviewed | The 50 updated last | `reviewedCut` |
| Closed PRs you've reviewed | The 30 updated last | `closedCut` |
| Your reviews on a PR you've reviewed | The latest opinion and the latest review of 20 reviewers | Not marked |
| Commits of a PR you've reviewed | The newest 20 | Not marked |
| Reviews of a PR | The newest 30 | `truncatedReviews` |
| Latest opinion of each reviewer | 20 | `truncatedReviews` |
| Review threads | The newest 20, with their newest 10 comments | `truncatedThreads` |
| Top-level comments | The newest 30 | `truncatedComments` |
| Checks of the newest commit | 20 on For review, 100 on My PRs and in the read before an approval | `truncatedChecks` |
| Review requests and request events | 50 and the newest 50 | Not marked |

A For review PR reads no reviews, threads or comments. It reads the latest opinion of each reviewer,
which gives your own last review (for the Approve button), the count of other approvals and who
still wants changes, and the commit its target is on. A PR you've reviewed reads the last of those
too, with who's asked for a review, and its mark keeps it (`ReviewedMark.changes`).

GitHub only says whether a check is required together with the number of its PR, which a search
can't give. So when a check of a For review PR has failed, the poll asks for that in one more call
for all of them (`FailedChecksQuery`), and keeps the answer until the head, the target or the failed
checks change, or you refresh. A PR with more checks than the poll lists is asked for each time, as
a new failure could be one it doesn't see. That's about one point of GitHub's hourly limit, and
there's no call while nothing has failed.

A My PRs PR reads the whole conversation, and its latest opinions give the decisions. It also reads
its merge state (`mergeable`: mergeable, conflicting or unknown while GitHub works it out) and the
commit its base branch is on (`baseRefOid`), which the conflict rounds need, and it reads up to 100
checks rather than 20, because the CI rounds only act on a full list. That's the most GitHub gives
in one page, so with more than that no round starts for them, and Fix with Huginn says why (see
"CI"). On top of that it reads what the Merge button needs (see "Merging"): GitHub's merge state
(`mergeStateStatus`) and the merge settings of its base repository as you see them
(`viewerDefaultMergeMethod`, `squashMergeAllowed`, `mergeCommitAllowed` and `rebaseMergeAllowed`),
with what you may do there (`viewerPermission`). They're plain fields, so they don't make the query
cost any more. The settings come through `baseRepository`, which GitHub can give as null, so an
error in one of them only takes that object with it rather than the whole PR. When GitHub leaves one
of these out, or gives null, the button just doesn't show and the log names the field. A PR of yours
whose draft flag is missing counts as a draft for the same reason, and the log names that too.

The newest comments and reviews are the ones that say what's new, so a reply counts however long the
thread is. In a thread with more than 10 comments the poll doesn't know who opened it. Bifrost goes
on as usual with one it has dealt with before, and shows any other as an older comment, which waits
for Address comments. It starts nothing by itself, though the whole pull request is read after an
update, as with every cut list of threads, and that read knows. With more than 30 reviews and no
first Copilot review saved, each Copilot thread waits for Address Copilot comments, since the first
review may be one the poll didn't get.

A PR you've reviewed reads only what its Reviewed or Closed row needs (`ReviewedPR`): the title, the
author, when it last changed, whether and when it merged or closed, its head commit, its target
branch with that one's commit, your reviews and its newest 20 commits. Your reviews come from two
lists, the latest opinion and the latest review of each reviewer, because a review that's only a
comment never shows in the first. Your verdict is your newest approval or change request that still
stands. With neither it reads as Commented, and when the newest one was dismissed the row says
"Review dismissed" (`YourReview.isDismissed`). So a comment after an approval still reads You
approved, as it does on For review. The time of your review is the time of your newest one of any
kind, so the new commits count from the last time you looked: they're the commits after that
review's commit among the newest 20, and the count is unknown when that commit isn't there, after a
force push say, or once more than 20 commits have landed. A pending review isn't submitted, so it
doesn't count. Each list covers 20 reviewers, so on a PR with more than that your review can be
missing until you review again, and such a PR makes no new mark (see "What each poll records").

Neither of the reviewed searches ever fails a poll. When one is missing or can't be read, the answer
still counts and that list counts as cut, while an error inside one PR only drops that PR. GitHub's
errors on those two searches are kept apart from the others, so they never stop For review and My
PRs from seeing that a request has gone. A closed PR whose state is neither merged nor closed is
left out and counted with the dropped PRs. The closed search only reads the 30 updated last, so a
kept PR that closed while Bifrost was off, behind more than 30 other closes, stays in Reviewed until
something on GitHub updates it.

Each check carries its name, its outcome and where it comes from (`HeadChecks`). A check run of
GitHub Actions (the app `github-actions`) also brings its job ID and the ID of its workflow run,
which is what Bifrost needs to read the job's logs and re-run it. A check run of any other app, an
Actions run that lacks either ID, and a commit status from another CI service only ever show their
state. The failed jobs are the Actions jobs whose conclusion is a failure, a timeout or a startup
failure, in job ID order, and their IDs together form the key of that failure. The failed checks
that aren't Actions jobs are listed separately, as something only you can look at. An Actions job
that was cancelled or needs an action is in neither list, and so is a finished check whose result
Bifrost can't read. The CI state still counts both. The count of failed checks on the row counts a
cancelled or action-required job, but a check with an unreadable result only through GitHub's
combined result. Either way, "no failed jobs" never means the head passed.

One answer says how the checks of a head are (`HeadChecks.verdict`), made from GitHub's combined
result first and then the list, since GitHub can still list an old failure next to a pass:

| Verdict | When |
| --- | --- |
| Passed | GitHub's combined result for the head is `SUCCESS`, and nothing on the list is still running |
| Failing, with the jobs a round can act on | The combined result is `FAILURE` or `ERROR`, every check is done and Bifrost read all of them. The jobs can be none, when another service failed or a job was cancelled |
| Running | The combined result is `PENDING` or `EXPECTED`, or a check on the list is still going |
| No checks | GitHub says the head has none |
| Unread | The result belongs to another commit, is missing or is a word Bifrost doesn't know, the head failed and part of the list is missing, or GitHub gave nothing for the checks with an error next to it, as it leaves them out in the same way when there are none |

GitHub also makes a test merge of the head into the target branch (`potentialMergeCommit`). Hardly
anything puts a result there, as the jobs of a workflow report on the head, but when something does,
GitHub wants that commit to pass too. So Bifrost reads its combined result with the checks, as
`HeadChecks.testMerge`, and goes by GitHub's own `mergeable` for the rest:

| GitHub says | Bifrost takes it as |
| --- | --- |
| The merge is settled, and the test merge has no checks | Nothing to wait for |
| The merge is settled, and there's no test merge, for a conflict say | The same |
| The test merge has a result | That has to be a pass as well. A failure or a run shows on the row as CI failing or running |
| `mergeable` is `UNKNOWN`, whatever commit is still listed | Not known yet, as after a push or a new target. The next poll or read settles it |
| The answer leaves it out, or Bifrost can't read it | Unread |

It's not part of the verdict, because a CI round can only fix or re-run what's on the head.
`ApproveGuard.refusal(of:)` is the one place that puts the head and the test merge together, for the
button on the row, its tip and the click.

A check also brings the time it began: when its run was created, so a re-run keeps the first time,
or its own start when it has no run. Together with the last change of the target branch, by hand or
when a PR below it merged, that tells which checks began before the PR got the target it has now.
Those get one note, "2 of 5 checks started before the target changed to main. They may not have
tested these changes against it. Re-running them tests the old target again.", with the last
sentence only when one of them is a GitHub Actions run. It's in the tip of the checks' mark on My
PRs and of the state on For review, in the tip of Approve, and in the question before a merge
(`RowText.oldTarget`). It stops nothing, as GitHub takes those results too, and no note is no
promise that a check did test the new target.

Only the first verdict is ever a pass. `CIRule.need` answers the narrower question, whether the jobs
a round took still fail, by their job IDs, so a new attempt of a job is never taken for the old one.

A conflict or CI round doesn't trust a poll that may be a minute old, so it reads the head of the PR
again first (`HeadQueries`, the read `pr-head`). That read asks for the state, the author, the
branches and their commits, the default branch, the merge state and the same 100 checks, with the
owner, repository and number as variables. It fails when GitHub gives no known state, no head
commit or no fork flag, because the push target comes from it. Errors that come next to a full
head are logged and the read carries on, as in a poll.

The review window reads the pull request you have open in it with the same fields and a few more
(`OpenPRReader`, the read `openPR`): GitHub's merge status, what the reviews add up to, and for a
merged one the first parent of its merge commit, which is what the target was just before. Its
conversations come from the full read of a request round (`RequestQueries.full`).

It also asks GitHub whether each check is required to merge that PR (`isRequired`), and only here,
so the poll stays as it is. That's a second list of the same checks in the same call (`required`),
because GitHub never gives null for the field: an error in it takes the whole check with it, and it
mustn't be missing from the real list. `HeadCheck.need` is then required, not required or not known,
and not known is what's left when GitHub leaves it out, refuses it or cuts the list. It's only for
what's shown. An approval and the rounds go by every check as before, and Bifrost reads no
protection rules.

The conflict and CI rounds act on the checks and the merge state, so Bifrost reads them with care.
A check value it can't read never makes the checks look done: a check whose progress is unreadable
counts as running, and a rollup, a list of checks, its nodes or its page info that Bifrost can't
read, or a node that isn't a check run or a status, marks the list cut. Checks with no head commit,
no commit ID or no head ID aren't the checks of the head, so they read as unread. A missing or
unfamiliar merge state leaves the PR with no merge state at all, and the PR itself always stays.
When GitHub leaves out one of these fields or sends it in another form, the log names that field
the first time it happens in a run of the app, so a change on GitHub's side shows up in the log
instead of quietly breaking a round, without repeating at every poll.

Some details that the rows rely on:

- A request is direct when you are one of the requested users, and a team request otherwise. The
  request time is the newest request event for you (direct) or for any team (team), or the time the
  PR was created when GitHub gave no event.
- The checks of the newest commit give one state: failing, running or passed. A result for another
  commit than the head counts as running, and a PR with no checks has no state. A failed state with
  no failed check among the checks read still counts as one failed check.
- An author is trusted when they are an owner, a member or a collaborator of the repository, or
  Copilot (a bot with the login `copilot-pull-request-reviewer`). You are never a trusted author of
  your own PR, and no other bot is trusted (`Authors`).
- GitHub can answer with data and errors together. The poll then keeps the data, remembers the
  errors for the panel and logs them as private. Only an answer with no viewer, or with errors and
  no result for the For review or the My PRs search, fails. A PR with no valid key, such as an odd
  repository name, is dropped and counted; the rest stay.

## The state

Reviews keeps everything it knows in `~/.bifrost/reviews/state.json`. The file holds the time
Reviews was first turned on and the items that were open then, the start of new work (`fixFrom`),
whether you've agreed to automatic request rounds (`autoFixConsent`), conflict rounds
(`conflictConsent`), the push of what those make (`mergePushConsent`) and CI rounds (`ciConsent`),
the queue, the review requests Bifrost has seen, the pauses and the For review rows you removed, the
comments Bifrost posted, the draft comments that an older Bifrost left on GitHub, and a record for
each PR: its sessions, the round that's running, the items it has handled (each with the time of its
last reply, so a newer trusted comment makes it work again), the items held back by a failed round,
Huginn's open questions, the writes of the last request round (the outbox), the reviewers it asked
for a new review, and a Address comments or Address Copilot comments click that's waiting for its
round. The record also keeps Bifrost's attempt at the merge conflicts of the last head and base
(`conflict`, with the finished merge that waits for you as `kept`, the files that had conflicts as
`files` and the branch it merged as `target`), the CI budget of the current chain of commits with
the failure it took and its question for you (`ci`), and a Resolve conflicts or Push merge click
that's waiting for its round, or whose round is still running (`resolveNow`). Bifrost writes these
fields only when they have a value, so a file from an older release reads without them. The types
are in `BifrostReviews/Model/State/`, and the store in `Services/State/ReviewsStore.swift`. Its lock
is the shared `FileLock` of BifrostFoundation, which the Daily update store uses too.

A few fields are only there while they matter. A review request has `noticeWaitsForCI` while its
notification waits for a failed check (see "What each poll records"), with `knowsOptional` unless
the wait is from 2.0.0 or before, and `waitsAsDraft` once the PR was a draft during that wait. A
PR's record has `reworkOnly` while a Revise or Redo click waits for its round, so a restart still
gives that round only the proposals you sent back. A round only clears it when it took every item
you've answered, so a rework you asked for while another round ran or posted keeps it through that
round's start, failure or end. The file has these fields only while they're true. A PR's record also
keeps `keptSentFrom`, the `sentFrom` mark of an item whose question went while an earlier Apply's
reply may still be on GitHub: a held item whose new held change the round couldn't keep, a sharer a
rework dropped because its thread resolved, or an item you handle yourself. The item's next question
takes the mark back, so its Apply still looks on GitHub before it posts. A held item keeps its mark
while it's held, and any other item for a day after its question went. And it keeps the PR's own ID
at GitHub (`id`), so the record can follow the PR when its repository gets another name (see "What
each poll records").

A question whose reply has your words has them in its `ask`, like any other reply, and keeps
Huginn's own in `agentReply`, which is only there while the two differ.

Three more fields keep the PRs you've reviewed for the Reviewed and Closed tabs
(`ReviewedMarks.swift`). `reviewed` holds a mark for each of those PRs: its title and author, your
verdict (`APPROVED`, `CHANGES_REQUESTED` or `COMMENTED`, as GitHub names a review's state), the time
of your review (`reviewedAt`) and of the PR's last change (`updatedAt`), and the new commits since
your review (`newCommits`, a count, or -1 when it's unknown). `dismissed` is there when your
approval or change request was dismissed, next to the verdict `COMMENTED`. A PR that has merged or
closed also has its `closure`, `merged` or `closed`, and when that happened (`closedAt`). `cleared`
keeps the time of each Clear, and `reviewedFrom` the time of the first poll that read the reviewed
search, which decides which closed PRs count (see "What each poll records"). Like Bifrost's other
fields, these are only in the file once they have a value, and so are a mark's `newCommits`,
`dismissed`, `closure` and `closedAt`. A mark that's lost a field, or has one Bifrost can't read,
goes on its own while the rest stay, and the log names `reviewed`.

`opened` holds the time until which you've seen what each PR says in the review window, for the
newest 1,000 of them, so the window's list can tell what's new since
(`docs/behaviour/review-window.md`). That's when its conversations were read that were up while the
window was in front, so a comment that came in while you were in another app is still new. It's only
in the file once you've left one there.

`rules` holds the rules of each repository (see "Rules" under "Review rounds"): its `name`, GitHub's
number for it (`id`, or null until Bifrost has read it), and for each rule its ID, its text, and the
finding it was made from with that one's title and the number of its PR. The `name` is null when
another repository has it now. An older Bifrost leaves the field as it is.

An open question also says what kind of ask it is, in its `ask` field. Most needs-you items are
proposals you can apply, and each kind keeps what Apply needs. A held change keeps its commit, the
base it sits on, its message, paths and diffstat, and the item whose result made it, since one held
change can cover two items that need the same file; the commit itself waits in the PR's clone under
`refs/bifrost/held/<number>/<commit>` (see "Running git"). A ticket edit keeps the ticket's key, the
field, a short description of the edit and the reply to post once it's done, and later the field's
whole text now and after the edit, or `prepareFailed` when Bifrost couldn't work that out with the
board (with `tooLong` when the text is over the limit), and `doubtful` after a write that Bifrost
couldn't confirm. A held reply keeps its text, and choices keep two to four labels with exactly one
suggested, each with its detail when it has one (2.0 and older skip that and show the label alone).
A detail that can't be read goes by itself. For a proposal, the question's text is its summary and
`proposal` is the one line that says what's ready and why, while `outOfDate` is only there once the
PR has moved on and the proposal no longer applies as it is. `thread` is only there once something
has happened to the question's conversation on GitHub (see "Finished on GitHub"): `resolved`,
`reopened`, or `broughtBack` when you want to use the proposal anyway. An older Bifrost drops the
field and shows the question as pending, as it always did. A CI fix that Bifrost held for you is one
of these questions too, a held change under the fixed item `bifrost-ci-fix` rather than a GitHub ID
(see "CI").

A plain question has a reason instead: `off-limits` for a comment that asked the session to break
its rules, and `unrelated-ticket` for a ticket edit whose key isn't one of the PR's. A question
saved by an older release has no `ask` at all, so it reads as a plain question (`asked`) and its
card shows its own text with an answer box. Bifrost never applies anything from a damaged entry, so
an ask it can't read in full (an unknown kind, a commit that isn't a full ID, a list of choices
that isn't two to four with exactly one suggested, or a text over its limit) drops the whole
question.

Every field is optional, so a file from any earlier release opens unchanged, and the read is lenient
one field at a time:

- A field of the wrong form gets its empty value and the other fields stay. The log names the
  fields it dropped, each one once in a run of the app, never a PR key or any other text from the
  file.
- An outbox is all or nothing. One damaged write drops the whole outbox, because Bifrost must never
  send part of a damaged list of writes.
- A conflict or CI record that Bifrost can't read in full is read the way that starts no more
  automatic work on that PR. If a CI record loses any field, or holds a count it can't read, its
  fixes and re-runs count as used up, and a chain with a bad commit in it is read as no chain at
  all. A CI record with other fields but no chain counts as damaged in the same way, because a good
  save never writes one like that, so it can't hand a PR a fresh budget. A conflict record whose
  outcome can't be read keeps its head and base as a failed attempt with no reason, so Bifrost never
  tries that pair again by itself and the row offers Resolve conflicts; only a record without a
  readable head or base goes. You can still start a round with a click.
- A PR record that loses any field, isn't an object at all, or holds a null conflict or CI field
  (Bifrost never writes null there), may have lost its conflict record with it, and so may a
  list of PRs that loses a record (a list that isn't an object, a key that isn't a PR, or two
  keys for one PR). Bifrost doesn't guess which pair was tried: the first poll that lists such a
  PR records its current head and base as a failed attempt with no reason, so no automatic round
  starts on that pair and the row offers Resolve conflicts. When the list itself lost records, every
  PR of the next complete poll is treated that way. The log says which PRs. The file keeps this
  doubt until a poll settles it, so a quit before the first poll doesn't lose it.
- A top-level field that Bifrost doesn't know survives a save untouched.
- PR keys keep GitHub's spelling, `Owner/Repo#12`, but a lookup ignores case, so the poll's
  `owner/repo` #12 finds the PR that's in the file as `Owner/Repo#12`. If two keys differ only
  in case, the first in sorted order wins, the other goes, and the log names the field. A save
  writes the key in the spelling it kept.
- Times are milliseconds since 1970 in the file and dates inside the app. A number beyond the range
  of a JavaScript date isn't a time.
- A file that doesn't parse gives an empty state, and the first save copies it to
  `state.json.unreadable` first and logs where the copy is, as every store does
  (`docs/behaviour/stores.md`, Loading a file). A file whose top level isn't an object, such as
  `[]` or `null`, counts as one that doesn't parse, so it's kept aside too.
- A file of another version, from a newer Bifrost for example, stops Reviews from starting, and
  nothing writes to the folder: there's no save and no unreadable copy. The line says the data comes
  from a newer Bifrost, or, for a file with no version or one that Bifrost doesn't know, that it
  leaves the data as it is. A newer app that shares the folder loses nothing.
- A file that can't be read at all, because of its permissions for example, stops Reviews from
  starting too, with a line that says why, so Bifrost never writes over a state it didn't read.

There can be a `state.json.before-native` next to the file, which is a copy that an earlier version
made. Nothing reads it any more, and Bifrost leaves it where it is.

| List | Kept |
| --- | --- |
| The queue | The oldest 200, one entry for each PR and kind (the oldest wins) |
| Posted comments and draft comments | The newest 2,000 of each |
| Voice pairs | The newest 1,000 |
| The PRs you've reviewed, and the clears | The newest 1,000 of each, by the time of your review and of the clear |
| Held items of a PR | The newest 200, each once |
| A question, its place and its answer | At most 500, 300 and 2,000 UTF-16 units, or the question goes |
| A proposal's line, a held reply and a choice's label | At most 300, 4,000 and 100 UTF-16 units, or the question goes |
| A held change | A message of at most 4,000 UTF-16 units and 1 to 200 paths, or the question goes |
| A ticket edit | A key of at most 40, an edit of at most 300, a reply of at most 4,000 and whole texts of at most 10,000 UTF-16 units each, or the question goes |
| A question about failed CI and its answer | At most 500 and 2,000 UTF-16 units, or the question goes; the first 5 names of failed jobs |
| The chain of commits of the CI budget | The newest 8 |
| The quote of a question: author, text and link | At most 60, 600 and 500 UTF-16 units, and the link must be https on github.com, or that part goes |

A change updates the state at once and then saves it. The saves run one at a time off the main
thread (the shared `SaveQueue`), and a change that arrives while a save runs goes out with the next
one, so the file always ends with the newest state. A change hands back a ticket that says whether
the file holds it, so a request round can save its plan of writes before it sends anything to
GitHub, and stop if that save fails; a click that only needs the new state (Snooze, Remove, the
consent) doesn't wait. Every change gets a number, and a ticket gets the result of the first write
that carried its change. A failed write, a write that the store had to skip (because it couldn't
keep a copy of an unreadable file first) and an update after the store closed all count as not
saved. A failed save is logged, and it goes again after 5 seconds, then 30, then every minute, with
the next update, even one that changes nothing, and once more when the store closes.

### What's saved of your review

The result of a review round is yours until you send it, and so is anything you type for GitHub.
Both are on disk in a file for each PR: `~/.bifrost/reviews/prs/<owner>/<repo>/<number>.json`, in
lower case and with the mode 0600. It isn't in `state.json`, because an older Bifrost drops a field
of a PR it doesn't know. An older Bifrost never looks in this folder, so the files wait there for
the next newer one. The store reads them when it opens and only writes them while it holds its lock,
and Remove all copies leaves them alone.

| Field | What it holds |
| --- | --- |
| `version`, `pr` | 1, and the PR as `Owner/Repo#12` |
| `draft` | Everything you've typed for GitHub and not sent (see "Your draft") |
| `notes` | Your private notes, which are never sent: each one's `id` and text, and unless it's about the whole PR the same anchor as a comment in the draft has |
| `edits` | New words for comments you've sent, until they're on GitHub: each one's `id`, the `comment`, what it said when you started (`was`) and your `text` |
| `messages` | The message you're writing for the commit of a fix, by the fix, until you save it (see "Your draft") |
| `answers` | What you've typed for Huginn and not sent, be it an answer, a "Something else" or the notes of Revise: the `item` it's about, or the `head` when it's about the checks, the time of the question (`at`) and your `text`. It only shows for that question, and it goes when you send it or clear it, or with the first poll after the question has gone. When `state.json` couldn't be read whole, the question may only be missing there, so every answer stays for that run of the app |
| `replies` | What you're typing over a reply of Huginn's in the sheet of Apply all and haven't saved, with the same fields as an answer. It goes when you save it or press Cancel, when the reply is posted or sent back, or with the first poll after its question has gone |
| `viewed` | The files you've marked as viewed, by path, each as it was at that moment: the blobs of its two sides (`old` and `new`), their modes (`oldMode` and `newMode`) and the path it was moved from (`oldPath`). The mark holds while the file still has all five |
| `place` | The line you left: its `path`, `side` and `line` |
| `runs` | The result of each review round, oldest first: its `id`, the `commit` it looked at, the `base` at that moment (its `branch` and all the `mergeBases`), the time, the verdict with its reason, the private note, the summary with your version of it (`editedSummary`) and its state (`summaryState`: `drafted` once it's in your draft, `submitted` once that went), the findings, whether you've `sent` a review of it, and when its findings were last updated (`updatedAt`) |
| `runs[].findings` | Each finding's `id`, kind, text, path, line and side, the text of its `lines` on that commit, your version of the text (`edited`), and its `state`: `open`, `included`, `dismissed`, `submitted`, or `drafted` once it's in your draft, as a comment or in the summary. That one only goes with the draft, so it doesn't go twice, and it's `open` again when you delete the comment or the draft. One in the summary is `submitted` once that went, and has `movedToSummary` when it has a place, as it's there because its lines aren't in the diff. One whose tick didn't start as its kind has it, after an update, says what it started as (`start`: `open`, `included`, or `dismissed` by a rule), so Bifrost can tell what you changed. One that was in an earlier review too has the ID it had there (`earlier`, see "A later review"), and one that a rule covers has the rule's (`rule`) |
| `earlier` | Texts an earlier build kept without the review they belong to, until you delete them |
| `submission` | What one click sent, or is still sending: when you clicked, the account, the commit, and a list of `operations`, each with its `state`, exactly what goes, what you already had there before its first try (`before`), and the ID GitHub gave it. The state `differs` without that ID means only you can settle it. A submission of your draft has several (see "A submission") |
| `lastReview` | The newest review of yours that GitHub has confirmed: its `commit`, GitHub's time and its `base`, as a run has them. Without the `base` nobody can compare with it, but it's still your last review (see [Since your review](review-diff.md#since-your-review)) |
| `unreadReview` | The time of a review on GitHub that Bifrost couldn't read, or that may only be a reply. Until it's known, nothing is compared |
| `tried` | For each reply or review that went without an answer and that you then took out of its submission: what you already had there before its first try. A reply goes by its `id` in the draft, a review by its commit, and both by the account that sent them, so an old review by somebody else who signs in is never taken for yours (see "A submission") |
| `goneSince` | When a poll first said that the PR has closed or left every list |

A new round adds its result beside the earlier ones, so nothing you edited or ticked is replaced.
What you did to a finding that's still there goes along to the new one. An update of the findings
goes into the run it's about and leaves yours as they are too (see "Review rounds").
What you type is saved within a second, and at once when Reviews closes or Bifrost quits. Each save
is a whole new file that takes the old one's place, so a crash in the middle leaves the text from
before. A save that fails is tried again by itself, but a round whose result can't be saved fails
with its reason, so the row never shows a result that would be gone tomorrow. Nothing in these files
is ever sent by itself: a click sends what the panel shows.

While a save keeps failing, as on a full disk, the PR counts as unsaved (`ReviewFiles.unsaved`), so
that its window can tell you that the text would be gone after a restart. The text itself stays as
you typed it. A quit starts the last save before it waits for anything else, because a round that's
ending can use up most of the time a quit has, and it tries a save that failed once more.

#### Your draft

The draft of a PR is the one home for anything you type for GitHub (`ReviewDraft`), so there's never
a second copy in a box or a window that could go missing with it. It's what the review window writes
in.

| Field | What it holds |
| --- | --- |
| `comments` | Each comment's `id`, its text, whether it's `finished`, the `finding` it was made from if there was one, and its anchor: the `commit` its lines were read at, the merge base that was compared with (`base`), their path, line and side, and what they said (`lines`) |
| `replies` | Each reply's `id`, its `conversation`, the time of what was newest there on your screen when you wrote it (`lastSeen`), its text, whether it's `finished`, and the `fix` it's about if there is one |
| `summary` | The text of the review itself |
| `resolves` | The conversations you've ticked to resolve, each with the time of what was newest there on your screen when you ticked it (`lastSeen`), and the `fix` it came with if there is one. It's a list of its own, so a tick never changes a reply or anything else in the draft |
| `fixes` | The changes Bifrost has ready that you want to push, in your order: the `item` each was made for, and the `commit` as you saw it on its own page |

A comment or a reply is there as soon as its box opens. It isn't `finished` until you add it to the
draft, or while its text differs from what you added, which means it's never sent but never lost
either, whatever closes the box. An empty one goes when its box does. The decision to approve
or to request changes isn't in the file at all, so after a restart you choose it again.

A fix that can't be pushed any more, or that you take out, leaves the draft, and its replies are
unfinished from then on (`ReviewDraft.takeOut`), since what they say isn't true without it. They
keep the `fix`, so adding it again brings them back. A tick that came with the fix goes, and one you
made yourself stays.

The message you're writing for the commit of a fix is beside the draft, in `messages`, by the fix.
Nothing sends it from there: the commit only gets it once you save it on the page of the fix.

A push doesn't move your comments, as a comment that ends up on the wrong line is public. Each one
stays on the commit you wrote it on until you move the draft, which moves all of them at once
(`ReviewDraft.move`). A comment on an old line also needs moving when the merge base changes, for
example because the PR has another target now, since the same line number is then a line of another
version. A comment only goes to a place that holds exactly the same lines on the same side of the
diff. The others stay where they were, for you to place by hand, and so does everything you typed
while Bifrost was looking.

A comment, a reply, a tick or a private note that this Bifrost can't read stays in the file beside
the others, and an odd viewed mark or place only counts as missing, since you never typed those. A
draft of a form it doesn't know at all counts as one of a newer Bifrost, so the file stays where it
is, as below. Whoever changes the form of a field raises `version`, so that every Bifrost before it
does the same.

#### A submission

A submission of your draft is one list of writes, with the text of each frozen when you click
(`SubmissionList`). `Submitter` sends it, and only from a click in the sheet of the review window.
Bifrost Inside sends none (`shell.md`).

The list always has the same order. A push of fixes goes first, so no reply says "fixed" before the
fix is there. Then comes each reply, followed by the resolve you ticked for that conversation, and
the ticks that have no reply. The review with its decision is next, so an approval never goes before
the answers under it, and asking people to look again is last. Anything that isn't finished stays
behind, and so does a tick on a conversation whose reply is still in an open box.

| `state` | What it means |
| --- | --- |
| `notSent` | It hasn't gone. One that GitHub refused has GitHub's words with it (`reason`) |
| `sent` | On its way. After a restart it means Bifrost can't be sure |
| `hidden` | GitHub put the reply in your pending review, so only you can see it |
| `differs` | GitHub has something else than what was sent, and only you can say whether that's it |
| `confirmed` | It's on GitHub |

It goes from the top and stops at the first one that isn't confirmed. That one is saved as `sent`
before the write, so a crash leaves a doubt and never a second copy, and it leaves the draft in the
save that confirms it. Until then the draft still has it, though locked, so taking one out of the
list loses nothing. A reply that you take out takes its resolve along. After a restart nothing goes
until you click again.

If it stops before anything's on GitHub, the list goes and your draft is just as it was, so you can
change it and submit again. Once some of it is out, the rest stays a list. **Post remaining** sends
that, or you can move it back to the draft.

Only one thing in Bifrost writes to a pull request at a time (`PRTurns`). A submission waits until a
round, an Apply, a merge or an update of the branch has finished there, and says "Waiting for
updates to finish". Then it reads everything again and goes by itself. Until then you can change
your mind: Cancel, or closing the sheet, takes the click back, and your draft is open again. Once
it's reading or sending, closing the sheet stops nothing. A round waits for a submission too, while
Merge and Update branch do nothing and say so. As long as a list has something left for a
conversation, no round answers there, and the conversation waits for a later one.

Each reply and each resolve also keeps the time of what was newest in its conversation when you'd
last seen it (`lastSeen`). A comment that came or was edited after that counts as new, after a
restart too, and holds the write until you've been shown it. **Keep reply** then sends yours anyway,
also in a conversation that somebody has resolved. A reply and its resolve go by what you'd seen
when you wrote the first of the two. GitHub's times are whole seconds, so a second comment from that
very second holds it as well, as nobody can tell whether you saw both.

One in doubt never goes again by itself. A read looks for it right after the write, after each poll
and when you click **Check again**: a reply by its conversation, your account, its text and what was
there before, a review by its content, and a resolve by whether the conversation is resolved. It
only counts as not sent after two complete reads without it, half a minute apart, and a read that
failed or was cut counts for nothing. If GitHub has another new comment of yours there by then, it
can be this one with other words, so you decide: **On GitHub**, or **Not on GitHub** to send it
again. After **On GitHub** your own comments there don't hold the resolve that goes with a reply.
One that was tried and counts as not sent is looked for once more before it goes again. If that read
can't tell, nothing goes, and if it finds something of yours with other words, you see that first.

What GitHub's answer says is enough for a reply and a resolve, as it has the new comment, or that
the conversation is resolved. A review is read back, since GitHub can put a comment on another line.
When it has, you're told, and what you wrote stays as earlier text. A review that GitHub confirms
also gives the pull request its Reviewed mark. A submission of only replies doesn't. The same save
makes it your last review, with the commit, the target and the merge bases of the comparison you had
on the screen and GitHub's own time, so "since your review" can start from it
(`docs/behaviour/review-diff.md`).

What was there before (`before`) is saved at the first try and never replaced. So when you answer
"Done." where you said "Done." last week, the old one is never taken for the new one, and one that
turns up after it had counted as not sent is found before it goes a second time. When you take one
out after a try, `tried` keeps it, so that this still works when you submit it again later.

Before the first write of a click everything that's left is checked against one fresh read, and
before each further one only that one is (`SubmissionChecks`). The account, the PR and its state
have to be right, with no pending review of yours, and each conversation open with nothing new in
it. A conversation with more than 100 comments can't be read whole, so nothing goes there. A review
also needs the same commit and no review of yours that the list didn't know, and one with a comment
on an old line needs the same merge base. Whatever wasn't read holds it. Another target doesn't hold
a Comment or Request changes, as those name the commit they're about. GitHub can take a few seconds
to show a commit that the list has just pushed, so it's read up to five times more before that stops
the review.

An approval needs the same target too, and a comparison that was on the screen for just this commit
and this target, with one merge base, which has to be the one the list was made with. When the
target has moved on since, it still goes if Git finds the same merge base again and the target's old
tip in its history. Git can take minutes over that, so the last read before the write asks the
branch for its newest commit once more. If that's another one than Git looked at, the approval stops
and waits for a new click. CI has to have passed on the commit. The comparison is never saved, so
after a restart an approval needs a new look, and a comment never needs one. A draft with something
in it that only a newer Bifrost can read can't go with an approval, as you couldn't see what it
leaves out.

A list with something in it that this Bifrost doesn't know, or in another order, sends nothing and
stays as it is.

**The fixes go as one commit.** You put each one in from its own page, and before the sheet can send
anything Bifrost puts them on top of each other on the head that's on the screen
(`FixWork.putTogether`). A fix only counts when its patch comes out exactly as you saw it. If one
doesn't fit on the others, the sheet names it and nothing goes until you take it out, as Bifrost
doesn't try to sort that out. The fix keeps its card, so you can send it by itself. After the others
have gone it's checked against them once more, and if it still doesn't fit its card goes out of
date, with Redo. Git can put a fix in the wrong function when an earlier one renames the function
and adds one like it below, so Bifrost refuses two more things. One is another heading, which is the
line a function starts with that Git writes above each change. The other is a new copy in the file
of the lines the fix goes on, as methods of one class all have the class as their heading. That can
keep out a good fix too, such as one further down in a function whose first line an earlier fix
changes, but that's better than a change in the wrong place. It doesn't catch every case: when the
earlier fix also changes the original close to those lines and leaves the copy as it was, inside one
class or in a file with no headings, the next fix can still end up in the copy. One that was made
again with other contents has to be looked at again, while one that a round only moved to a newer
head is still the same. With several fixes the commit message has the first one's subject with how
many more there are, and then each message in full. All the rest of the list is about the new
commit, so a comment on a line has to be placed on it before it can go, and a reply about a fix
can't go without that fix.

The push has the same checks in front of it as an Apply (`ApplyChecks`, see "The push and the
writes"): the kinds of files a held change can have, the workflow scope, whether each fix is still
needed, whether a CI fix's failure still stands, and that nothing else of Bifrost's runs on the PR.
Each fix is checked by itself, and it's needed as long as one of the conversations it answers is
open. One that the list resolves itself counts as open when it is, without another look at its
comments, as the list has done that. The look for a token, a secret from your environment or a path
in your home folder is made on the whole commit, and when it finds one the sheet says so and waits
for **Include despite the warning**. If somebody has pushed in the meantime, nothing goes. When
GitHub refuses the push, or it surely didn't get there, the list goes and your draft is as it was,
so nobody sees a reply about a fix that isn't there.

A push with no clear answer stays in doubt like everything else, and Bifrost only looks for it on
the branch. When GitHub signs the commit it makes one of its own, and the save that confirms the
push puts that one in the list, so the review goes on the commit that's really there. The cards of
the fixes then go as they do after an Apply. Until then each of them says "This fix is in a
submission that isn't finished. Open the pull request in Bifrost to finish it.", and it can't be
applied, sent back or cleared.

**Asking people to look again** goes to the people on the sheet and nobody else (`requestReviews`,
with the login and the ID the sheet had). The sheet only has the part when there's a fix in the
draft or you've opened it with Request review, and offers whoever's latest decision asks for
changes or was dismissed (`ReviewerRules.reviewersToOffer`). Without a fix it leaves out whoever has
been asked about that commit already. Right before it, Bifrost reads who GitHub lists as asked and
leaves those out, and if that's everybody it counts as done. Whoever has approved since comes off
the list, which is saved like that, and somebody new never joins it, also after a restart. When
nobody's left, no request goes and the sheet says "Nobody here can be asked for another review any
more, so no request was sent." until you remove it. The same read settles a request with no clear
answer. A round also asks people by itself ("New review requests"), so both keep who was asked
for which commit in one place, and nobody's asked twice for the same push. That holds as well when
they've answered since and GitHub doesn't list them any more. Pushing and asking are only for your
own pull requests.

#### Files Bifrost can't use

A file that Bifrost can't make sense of is never written over. One whose `draft`, `submission` or
`tried` has a form it doesn't know counts as one of a newer Bifrost, as below, since it may hold a
review that's on its way. Any other moves aside as `12.json.unreadable-` and a few letters, the
Reviews log says so, and the panel does too: "Bifrost couldn't read the text it had saved for this
pull request, so it kept the file as *name*. If you sent a review from here, check GitHub before you
send it again."

A file that can't be read or moved, or one of a newer Bifrost, stays as it is. It may hold a review
that's on its way, so no approval or review goes for that PR, from the row or from the panel, and
what you type there is only kept until Bifrost quits. A line above the panel's buttons says so as
soon as the panel opens, a review round on the PR fails with the same reason, and a click on the
row's Approve says it in the error line, with Open on GitHub next to it: "A newer Bifrost saved
something for this pull request that this version can't read, so it can't keep what you type or send
anything. Update Bifrost, or review on GitHub.", or "Bifrost can't read what it saved for this pull
request, so it can't keep what you type or send anything. Reopen Bifrost to try again, or review on
GitHub." If the folder itself can't be listed, that's true of every PR.

A field this Bifrost doesn't know survives a save at every level, and an operation of an unknown
kind or state keeps the buttons of that PR off. A run it can't read stays in the file as it is. It
may be the one of the row, with what you typed and what already went, so Bifrost never puts a fresh
one from `state.json` in its place. The panel doesn't open on it and nothing goes, from the row
either: "Bifrost can't read this review, so it can't show or send it. Nothing you typed on it is
deleted. Start a new review, or review on GitHub." The result of a new review works as usual.

What's saved of a PR goes 30 days after it merged or closed, or after it left every list of the
poll, unless it holds work of yours, a review that isn't settled, or something only a newer Bifrost
can read. Your work is any text you typed and haven't sent, a private note, a tick to resolve a
conversation, and until you've sent a review of a result, or of your draft on the same commit, also
anything else you did to it: a tick, a dismissed finding, a cleared summary. A poll that GitHub cut
short, or that came back with errors, can't tell whether a PR has gone, so it doesn't start or end
those 30 days, and a PR that comes back starts again. A file with nothing left in it goes at the
next start. A file that was moved aside stays, and the panel keeps mentioning it, until you delete
it. What a crash left of a write (`.tmp`) goes once a later write is in place.

`state.json` keeps a short mark of the last result for the row. A Comment or Request changes that's
only on your Mac has the value `local-comment` or `local-request-changes` there, because Bifrost up
to 1.7 shows any mark with no draft as "Looks good". It doesn't know these values, so it shows no
result and the row waits for you.

`SavedReview` and `ReviewRun` are the form of the file, `ReviewFiles` reads and writes them for the
store, and `ReviewFilesTests` and `KeptReviewTextTests` cover them.

### One copy at a time

Only one copy of Bifrost runs Reviews at a time, because two would post the same replies twice and
fight over the state. The store takes an exclusive lock (`flock`, with no wait) on
`~/.bifrost/reviews/.lock` when it opens and holds it until it closes, with the lock file kept open
the whole time, so even a crash frees it. The folder gets the mode 0700 and the lock file 0600. A
second copy is refused with "Reviews is running in another copy of Bifrost." and does nothing on
GitHub. Closing the store lets its last saves finish before it gives the lock up, and a store
that's dropped without being closed keeps the lock until its last save ends, so a new open never
reads the file while an old write is still on its way.

`ReviewsStateTests`, `ReviewsStoreTests` and `ReviewsLockTests` cover these rules, with a fixture of
each form the file has had in `Tests/BifrostReviewsTests/Fixtures/`. `EarlierFilesTests` opens whole
files as 1.0.0, 1.7.0 and 2.1.0 wrote them.

## The watcher

`ReviewsWatcher` polls GitHub while Watch GitHub is on in Settings, and it is the one owner of the
poll. It keeps the last good answer and gives the four tabs their rows.

- A poll runs, then a timer waits one poll interval from the end of the poll. Refresh ends the wait
  and polls at once. A Refresh during a poll starts one more poll when that poll ends, because the
  poll that runs can carry an answer from before your change. Several clicks give one more poll,
  and two polls never overlap. A new interval counts from the start of the wait that runs: a
  shorter interval than the time that has passed polls at once.
- A good poll first writes its marks into the state in one update, the requests and the PRs you've
  reviewed together (see "What each poll records"), and only then builds the rows. That order is
  why the first poll after the first turn-on shows no flash and sends no notification. The update
  runs only when the marks changed the state.
- Reviewed and Closed are built after For review, and a PR with a For review row stays out of them,
  also while that row is held for the end of an approval or a send, so a PR is never in two tabs
  and a new request for your review moves it back to For review.
- A review you give in Bifrost makes its Reviewed mark as soon as GitHub confirms it, or as soon
  as the check finds an unsure Comment (`noteReview`), because GitHub's reviewed search can trail a
  review by a minute or so. The mark takes the For review PR from the start of the write, so it's
  made even when a poll has dropped the request in the meantime, and the PR is in Reviewed as soon
  as its For review row goes. A review given on GitHub itself shows a poll or two later.
- Clear takes a PR off Reviewed or Closed only while it has a row there, so a clear never reaches
  a PR that has moved back to For review, and it changes nothing on GitHub.
- A poll that fails keeps the last good answer and its rows, and the panel shows the reason (gh
  missing or logged out, a timeout, or an answer that Bifrost can't read). The Event log has one
  row for each reason, "Bifrost couldn't check GitHub.", with how many polls failed that way. The
  next poll that works closes them.
- Each poll tells the health log: ok, no data (gh missing or logged out) or failed. Turning Watch
  GitHub off, or quitting, ends the timers and the poll, clears the rows, keeps the state, and tells
  the health log that Reviews stopped.
- A pause wakes its row with one timer set for the earliest pause end. No tick runs.
- A poll shows at most three new-request notifications. More new requests give one summary.
- A new direct request shows one notification, only while Notifications is on and the main window
  has no focus. Review ready, Question and a repository that needs trust use the same rules. A click
  opens the Reviews panel.
- A new request where a failed check stops a review sends no notification yet. One where only
  optional checks failed does, as you or Huginn can review it. While Bifrost can't tell which it
  is, it waits. Its notification waits for the first poll where its row flashes, and then it shows
  one time. If the row stops being a new request first (you review it, start a review or pause it,
  or others approve it), or the request ends, no notification comes. The wait is in the state, so it
  lasts over a restart. A poll where GitHub couldn't give the checks says nothing about them, so the
  notification goes on waiting.
- Somebody else's draft waits in the same way until it's ready for review, and then it's a new
  request like any other. One you've already looked at sends its notification as well
  (`waitsAsDraft` in its mark), unless you've snoozed it, or you or others have reviewed it.
- When the store can't open (another copy of Bifrost runs Reviews, or `state.json` has another
  version), the watcher doesn't poll, and the panel shows the message of the store.
- The attention dot is on while a row flashes, a review is ready for you to check, or Huginn has
  a question, in a review or on one of your PRs. Somebody else's draft, Reviewed and Closed never
  light it and never send a notification.

## The rows

The Reviews panel has a row for each PR, in one of its four tabs. The rows come from four things
only: the last poll answer, the Reviews state, the settings and the current time, so the same
inputs always give the same rows and the rules can be tested as plain values. `ReviewRows` in
`BifrostReviews/Model/Rows/` builds the tabs; `ToReviewRules`, `MyPRRules` and `ReviewedRules`
hold the rules, `RowText` holds the texts, and `ReviewsConfig` carries the Reviews settings in the
types the rules use.

Each row has two lines. The first has the repository, the PR number and the title, with a `team` tag
after the title for a team request, or a red cross for a PR whose checks failed, whose tip says how
many ("2 checks failed"). A My PRs row whose CI is running shows a small amber turning loader in the
cross's place instead, with the tip "The checks are running." A My PRs row whose CI passed shows a
green tick there, with the tip "The checks passed." The loader and the tick both win over the count,
because GitHub only says CI is running or passed while no current check has failed, so a count
beside either comes from an older run that a re-run replaced, or a cancelled one. Unknown or no CI
show nothing. With Reduce Motion on the loader keeps still. The second line has notes on the left
and a status on the right, and every text on a row has a colour and, where it helps, a tip.

Three things keep a PR off the panel altogether:

- **The ignore list.** An entry is `owner/repo` or `owner/*`, and both match in any case. The
  settings keep each entry trimmed and in lower case (`IgnoreEntry`), and `IgnoreRule.refusal`
  gives the reason when the editor can't take one.
- **Show team requests.** With it off, a request that only names one of your teams has no row,
  unless its review session is queued or running.
- **Remove.** On a row that others approved, Remove hides the PR in Bifrost and changes nothing on
  GitHub. It comes back when someone asks for your review again. The row also has Review, on the
  right of Remove and with the same tip and action as on any other row, for a PR in a repo you own
  that you still want to check. Review shows while a round can start.

| Ignore entry refused | Reason |
| --- | --- |
| Not `owner/repo` or `owner/*`: the owner is 1 to 39 letters, digits or `-` and starts with a letter or digit, and the repository is 1 to 100 letters, digits, `.`, `_` or `-` | "Use owner/repo or owner/*." |
| Already in the list, in any case | "That repository is already in the list." |
| The list has 50 entries | "You can keep up to 50 entries." |

### For review

A For review row is in one of these states, and the tab shows them in this order. Inside a group,
the oldest request comes first, except for paused rows, where the pause that ends first comes
first.

| Order | State | Right side | When |
| --- | --- | --- | --- |
| 1 | New request | The Review and Snooze buttons, with no text | A direct request that arrived after the first turn-on and that you haven't acted on |
| 2 | Review ready | "Review ready" | A Comment or Request changes from Huginn waits on your Mac, or you have a pending review on GitHub |
| 3 | Suggests: Approve | "Suggests: Approve" | Huginn suggested Approve for the head commit and posted nothing |
| 4 | New commits | "New commits", in amber, with the tip "Huginn reviewed an older commit. Review again to check the new changes." and a Review changes button | Huginn's review is on an older commit than the head, because the author pushed new commits after it |
| 5 | Review failed | "Review failed", with the reason as its tip | The last review round failed |
| 6 | Waiting for you | "Waiting for you" | A direct request that was open at the first turn-on, or that you acted on (a Review click or a round) since Bifrost first saw it |
| 7 | Requires trust | "Requires trust" | The review waits in the queue for you to trust the clone of its repository |
| 8 | Reviewing | "Reviewing", or "Question" in red while Huginn waits for your answer | A review round runs |
| 9 | Queued | "Queued" | The review waits for a free session |
| 10 | Snoozed | "Snoozed 42m", the minutes left and at least 1 | You snoozed the request |
| 11 | You approved | "You approved", in soft green | Your latest opinion approves the head commit |
| 12 | You requested changes | "You requested changes", in red | Your latest opinion requests changes on the head commit |
| 13 | You commented | "You commented", in amber | You commented on the head commit, and you haven't approved it or requested changes on it |
| 14 | Approved by others | "Approved by others" | GitHub's review decision is approved, so your approval changes nothing |
| 15 | Team request | "Team request", in the light cyan accent | The request only names a team of yours |

The state comes from the first rule that holds: a running or queued round (a queued round whose
repository needs trust is Requires trust; see "Clones and trust"), the team filter, a review you've
just given in Bifrost, a pending review, your review of the head, a failed round, Huginn's Approve
with nothing posted, a pause, others' approval, a team request, and last a new request or one that
waits for you. So a PR you've reviewed never flashes, and a pause hides the flash of a new request
until it ends.

A failed round shows ahead of a pending review, or a click on Review would seem to do nothing.

While you have a pending review on GitHub, whoever made it, the row says "Pending review on GitHub"
at the end of its second line. It doesn't stop a review round, whose result shows next to it, but no
review can go from Bifrost until you've submitted or deleted it, so the row has no Approve. Bifrost
never adds to it, replaces it or deletes it by itself, also not one that an older Bifrost made.

Your review of the head is your latest opinion on GitHub when it's on the head commit: an approval
gives You approved and a change request gives You requested changes. With no such opinion, a comment
of yours on the head gives You commented, and a comment never changes an opinion, so commenting
after you've approved still reads You approved. Your review counts only once the request isn't new:
someone who asks again on the same commit gets a new, flashing row. A review you've just given in
Bifrost (with Approve or in the review window) counts as soon as GitHub confirms it, even before a
poll lists it, and it stops counting once you start a new review round on the PR; see "Approve".
Only a new request flashes, and the panel also stops the flash when the Row flash setting is off.

A new request where a failed check stops a review (`PullRequest.checksStopReview`) doesn't flash
either, and it doesn't turn the For review count red or light the attention dot, as it doesn't need
you yet. When only optional checks failed it's a new request like any other. The held back row stays
a new request: it keeps its place at the top and the "Checks failed" text, but it has no Snooze,
since there's no flash to stop. At the first poll where no failed check stops a review (they run,
they passed, only optional ones fail, or the PR has no checks), and you still haven't acted on the
request, it flashes, turns the count red and notifies, as any new request does (see "The watcher").
A draft you're asked to review is held back the same way until it's ready for review.

New commits replaces Huginn's result when the head commit has moved on since Huginn's review. The
row shows no verdict and no Approve button, because Bifrost offers Approve only for the exact commit
that Huginn reviewed. The Review button starts a new review of the head, as on a new request. View
findings in the menu still opens the old result, with anything you typed on it, but nothing goes
from it, because its lines are lines of the older commit. For a draft that an older Bifrost left on
GitHub, the row's Comment or Request changes opens that draft instead. Failing or running CI still
replaces the text, so a failing CI on the new head shows "Checks failed".

When Huginn has a result for the row, the result replaces the text of the state, the line of the
author, size and age gives way to what Huginn did, and a dot of the same colour sits before the
repository. That's the result on your Mac or, for a draft that an older Bifrost left on GitHub, the
mark that belongs to your pending review.

| Result | Right side | Colour | Second line |
| --- | --- | --- | --- |
| Huginn suggests Approve | "Suggests: Approve" | Soft green | What Huginn found, such as "No findings", "2 nits" or "2 minor points and 1 nit" (for Huginn's old Approve draft, what it drafted) |
| Huginn suggests Comment | "Review ready" | Amber | What Huginn found |
| Huginn suggests Request changes | "Suggests: Request changes" | Red | What Huginn found |
| You deleted Huginn's draft to approve | "Draft deleted" | Grey | "Huginn review deleted" |
| Others approved | "Approved by others" | Grey | "2 people approved" ("Others approved" when the count is 0) |

The second line counts the findings Huginn listed. Each kind that has at least one finding gets its
count, in the order bugs, minor points and nits ("1 bug", "2 minor points", "1 nit"), joined the way
you'd write them in a sentence: "1 bug, 2 minor points and 2 nits". A review with nothing says "No
findings", or "Huginn drafted a summary." for a Comment or Request changes. That count also
decides what Approve does (see "Approve"). A mark that an older version of Bifrost saved has no
findings and no note, so its row reads "No findings", Approve approves it straight away, and its
menu has no View findings.

A draft that an older Bifrost left on GitHub says what Huginn drafted instead, such as "Huginn
drafted a summary and 2 comments.", from the draft comments Bifrost saved for it. When it kept none,
the line is "Huginn drafted a review."

Failing or running CI replaces the right side of a row that waits for you (a new request, Waiting
for you, a team request, a failed review, Suggests: Approve, Review ready and Snoozed), while the
second line keeps Huginn's result. The other states keep their own text.

| CI | Right side | Colour | Tip |
| --- | --- | --- | --- |
| Failing | "Checks failed" | Red | "Review and approval are off until the checks pass." |
| Failing, and only optional checks | "Checks failed" | Red | "Only optional checks failed. Huginn can review now, approval needs them to pass." |
| Running | "Checks running" | Grey | "Huginn can review now, approval needs the checks to pass." |

A failed review keeps its reason as the tip, also under CI. The other tips:

| Row | Tip |
| --- | --- |
| Review ready with Huginn's mark | "Huginn suggests: Comment - *why*. Click Comment to check the draft and send it.", with Request changes in the same form |
| Review ready with Huginn's old Approve draft | "Huginn suggests: Approve - *why*. Click Approve to check Huginn's draft." |
| Suggests: Approve, nothing found | "Huginn suggests: Approve - *why*." |
| Suggests: Approve, only nits | "Huginn suggests: Approve - *why*. Nits aren't posted." |
| Suggests: Approve, a finding above a nit | "Huginn suggests: Approve - *why*. Click Approve to check Huginn's findings." |
| Requires trust | "Click Trust at the top of the panel to start." |
| Queued | "Waiting for a review slot" or what holds this pull request up (see My PRs) |
| Question | "Answer in the session." |

*Why* is Huginn's own short reason, which the review skill asks it to write as one clause in lower
case with no full stop, so Bifrost adds the punctuation the tips show. A reason from an older result
that already ends with a full stop keeps it without a second one, and loses it only where a comma
follows. With no reason the line is just "Huginn suggests: Approve".

The second line of a row with no result has the author, the size (`+12 −3`, with a real minus
sign) and the age of the request: "just now" under a minute, then "5m ago", "3h ago" and "2d ago".
What's added is green and what's removed is red, and the one that's nothing isn't there.

#### What each poll records

After each good poll, `ReviewsState.recordPoll` updates the marks that the flash depends on, and
gives back the requests that arrived with that poll (`ReviewRows.isNewRequest` says the same for one
PR):

- The first poll after the first turn-on records the turn-on: its time, every open request as one
  that doesn't flash, the open items of your PRs, which then wait for Address comments, and the
  start of new request work (`fixFrom`) when the state has none. No request arrives with that poll.
- The first poll after `gh` switched to another account is a turn-on too. The state has the login of
  the last poll (`account`). What's open for the new account doesn't flash or notify, its comments
  wait for Address comments, `fixFrom` starts again, and Reviewed and Closed only have what that
  account reviewed. The requests of the other account stay for a day like any that's missing, with
  their pause and their Remove, as it can be back in a moment.
- A PR of yours with an ID that Bifrost knows under another name is the same PR after its repository
  was renamed or moved. Its record moves along, so nothing that's been answered is work again, and
  your cards are still there. The copy and the sessions stay under the old name and go as they do
  for any PR that left the list, and what a round hadn't sent yet waits for Address comments. With a
  round still running, it moves once that's over.
- A direct request on a draft gets `noticeWaitsForCI` and `waitsAsDraft` at every poll and is never
  one that doesn't flash, so it's new from the moment it's ready for review.
- A request that arrived after the turn-on is new. One from before the turn-on that only shows up
  later, because GitHub gives the first 50, isn't.
- A direct request made again after Bifrost first saw it is new again: it flashes, loses its pause,
  and Huginn's mark and the last round's error go. A team request made again keeps its pause.
- A request that's gone loses its entry, its pause and its Remove, so it's new when it comes back.
  It's gone at once when the answer lists the PR as closed, or as reviewed by you since the request.
  GitHub's search can also leave out an open request, and `gh` can be on another account for a
  while, so one that's missing with no such reason goes after a day (`missingSince`). An answer that
  was cut or had errors says nothing about a missing request.
- A removed PR shows again once its request time is after the time of the Remove. The Remove keeps
  the later of now and the request time, so a clock that runs behind GitHub's can't bring the same
  request back.
- A pause that has ended goes.

The time Bifrost first saw a request is never before the request time itself, for the same reason:
a slow clock can't make a request new at every poll.

After the rows, `ReviewsState.recordNotices` decides which new requests notify. A request notifies
one time, at the first poll where its row flashes:

- A request that arrives while a failed check stops a review gets `noticeWaitsForCI`, and it keeps
  that mark over the polls where that's still so. A poll only counts once GitHub has said which
  checks have to pass, or couldn't, so nothing goes out before that.
- 2.0.0 also waited for optional checks. A wait from then, without `knowsOptional`, stays quiet
  while only optional checks fail, so an update doesn't notify of all the old requests at once. It
  goes out when the checks run or pass, and once GitHub says that a required one fails it's a wait
  like any other.
- The first poll where its row flashes sends the notification and clears the mark. A later fail and
  pass of CI sends nothing.
- The mark goes with no notification when the row stops being a new request: you acted on it,
  started or gave a review, snoozed it (Snooze clears it at once), or others approved it.
- A PR with no row keeps the mark, because an answer can miss an open request. A request that's
  gone loses its entry, and the mark with it. A request made again is new again, with no mark.

In the same update as the requests, `ReviewsState.recordReviewed` brings the PRs you've reviewed
up to date for Reviewed and Closed:

- The first poll that has the reviewed search is the first run, and it sets `reviewedFrom`. It
  takes every open PR you've reviewed that the search lists, and from then on any PR that closes.
  A PR that closed before the first run never shows, so the tabs don't fill up with every PR
  you've ever reviewed.
- Each PR with a review of yours gets a mark, or brings its mark up to date: its title, author,
  last change, and whether and when it merged or closed. A PR that's reopened loses its closure
  and goes back to Reviewed.
- The verdict, the time of your review and the new commits only change when the poll's review is
  at least as new as the mark's, or has the same verdict. A poll that started before a review you
  gave in Bifrost can still list the review before it, and that never turns your verdict back,
  while a poll that lists the same review moves the mark to GitHub's time for it.
- GitHub also lists a reply or a single comment as a review, on the commit of that moment. You
  haven't looked at the new commits by saying thanks, so the mark keeps counting from your last real
  review. Bifrost reads your reviews to know which one that is (see
  [Since your review](review-diff.md#since-your-review)), and until it has, the mark or the Clear
  that's there stays (`OutsideReviews.told`). On a PR where you've never done more than that, your
  newest one is what it counts from.
- A PR with no review of yours in the answer, such as one where you only have a pending review,
  makes no mark, and only brings the title, author, last change and closure of a mark it already
  has up to date.
- A cleared PR stays cleared until you review it again after the clear, so new commits, a merge
  or a close don't bring it back. A Clear keeps the later of now and the time of your review, so a
  clock that runs behind GitHub's can't let the same review bring the PR back.
- No poll ever removes a mark, whether its searches are cut, fail or just stop listing the PR, so
  only Clear takes a PR off these tabs. While the reviewed search is missing or can't be read, a
  poll records nothing here and never starts the first run.

A review you give in Bifrost makes or replaces its PR's mark straight away
(`ReviewsState.noteReview`), at GitHub's time for it and with no new commits, and it brings a
cleared PR back. A comment there keeps the approval or change request you'd given before, as the
next poll will read it, so the mark doesn't stick on You commented.

### My PRs

A My PRs row shows the review status with a coloured dot, the reviewers, the later Copilot comments
and the older comments on the left, and what Huginn is doing on the right.

The rules start from the open items of the PR (`OpenItems`). Only a trusted author who isn't a bot
gives an item: an unresolved thread, the body of a review that requests changes or comments, or a
top-level comment. Copilot only counts through its threads: the threads of its first review are
treated like a person's, and those of a later review wait for Address Copilot comments. Each item
sits in one list:

| List | Holds |
| --- | --- |
| Work | New items, for the next request round |
| Older | Items open at the first turn-on or from before the start of new work (`fixFrom`), and the items held by a failed round; Address comments makes them work |
| Later Copilot | Threads of a later Copilot review |
| Questions | Items with an open question of Huginn |
| Posting | Items that a write of the unsent outbox names |

A handled item stays out of every list until a trusted person comments after Bifrost's last reply.
An open question waits until you answer it or a trusted person comments after it, and a held item
becomes work after Address comments or a trusted comment after the read of the failed round.

The review status comes from the first rule that holds. Who still wants changes is one rule for
these rows and the review window's list (`PullRequest.changeRequest`), so both say the same:

| Status | Colour | When |
| --- | --- | --- |
| Changes requested | Red | The latest decision of a human reviewer requests changes, and you haven't asked them to look again since |
| Comments | Blue | A thread is open in the work, the older items, the questions or the outbox |
| Approved | Soft green | A human reviewer approved, and no thread is open |
| In draft | Grey | The PR is a draft on GitHub, and none of the rules above holds |
| Awaiting review | Grey | Anything else, also with no reviewer |

Only threads give Comments. A review body or a top-level comment is still work for a round, but it
doesn't change the status, so a "Thanks" never hides an approval. Copilot is never a reviewer here:
its threads can make a PR show Comments, but it can never make one Approved. When GitHub cut a list
of the PR, the status has the tip "Bifrost read only the newest items of this PR."

The reviewers are the requested users, then the authors of the reviews, each once and never you,
with Copilot named "Copilot". Each name has the colour of the reviewer's latest opinion, and a later
comment doesn't change it:

| Reviewer | Colour |
| --- | --- |
| Approved | Soft green |
| Only commented | Amber |
| Requested changes | Red |
| Requested with no review, asked again after requesting changes, dismissed, or Copilot | Grey |

| Huginn state | Right side | Colour | Tip |
| --- | --- | --- | --- |
| Proposals pending | "3 proposals pending", or "1 proposal pending" | Amber | None. Button: Review |
| Proposals and questions pending | "2 proposals and 1 question pending" | Amber | None. Button: Review |
| Questions pending | "2 questions pending", or "1 question pending" | Amber | None. Button: Review |
| Requires attention, for your change | "Requires attention" | Red | Why your own request didn't go, or why the round didn't start (see "Your own requests") |
| Unpushed changes | "Unpushed changes" | Amber | "Blocks the merge. Ask Huginn to commit the changes, or discard them." Buttons: Open session, Discard changes |
| Unpushed changes, for a CI round | "Unpushed changes" | Amber | "Blocks the fix for failed checks. Ask Huginn to commit the changes, or discard them." Buttons: Open session, Discard changes |
| Unpushed changes, for a comment round | "Unpushed changes" | Amber | "Blocks new comments. Ask Huginn to commit the changes, or discard them." Buttons: Open session, Discard changes |
| Change not applied | "Change not applied" | Amber | "Not applied, conflicts come first. Discard the changes, then ask again once the merge is done." Button: Discard changes |
| Addressing | "Addressing 3", the items of the round | Plain | "Huginn is working on 3 comments." |
| Resolving conflicts | "Resolving conflicts" | Plain | "Huginn is resolving the merge conflicts with the base branch." |
| Fixing checks | "Fixing checks" | Plain | None |
| Queued | "Queued" | Grey | "Waiting for a session slot", or "Waiting for other work on this pull request" while your own request, an Apply or a discard runs on it |
| Requires trust | "Requires trust" | Grey | "Click Trust at the top of the panel to start." |
| Copying | "Copying" | Grey | None |
| Waiting | "Waiting" | Grey | None |
| Huginn error | "Huginn error" | Red | The reason the last round failed |
| Re-running checks | "Re-running checks" | Grey | "Bifrost re-ran the failed jobs and is waiting for the result." |
| Fork | "Fork" | Grey | "This pull request comes from a fork. Bifrost can't push there, so Huginn leaves its comments to you." |
| Conflicts resolved | "Conflicts resolved" | Amber | "The merge is ready on this Mac and hasn't been pushed. Choose Push merge or Discard merge.", or why it wasn't pushed. Button: Push merge |
| Conflicts | "Conflicts" | Amber | "This branch has conflicts with its base branch. Choose Resolve conflicts to let Huginn resolve them." |
| Conflicts, after a failed attempt | "Conflicts" | Red | Why Bifrost's attempt on this head and base failed |
| Ready to merge | The button Merge… | Soft green | None |

From the state, the Huginn state is the first that holds of: a round runs (Addressing for a request
round, Resolving conflicts for a conflict round, Fixing checks for a CI round), a round of yours
waits in the queue (Queued), proposals or questions wait for you (the pending texts), your own
change waits for you (Requires attention, for your change), the last round failed (Huginn error),
Bifrost re-ran the failed jobs of the head and is waiting for the result (Re-running checks), the PR
comes from a fork (Fork), a resolved merge waits for you (Conflicts resolved), and GitHub says the
PR has conflicts with its base branch (Conflicts). After those, a PR that GitHub says can merge
right now, and that isn't a draft, gets the Merge button in place of the text (Ready to merge, see
"Merging") unless writes of Bifrost's own still wait in an outbox, and every other PR is Waiting. A
round in the queue shows Copying while the clone of its repository runs, and Requires trust while
that clone waits for your trust (see "Clones and trust").

The pending texts count what you haven't answered yet. A held change, a held CI fix, a ticket edit,
a held reply and a set of choices each count as a proposal (`Ask.isProposal`, counted by
`ProposalRules.openCounts`), and anything else is a question, including an off-limits comment and
the question about failed CI while the row shows it. A proposal that's gone out of date still
counts, since it waits for Redo, but a held CI fix that's out of date doesn't, as nothing waits on
it (see the notes below), and one you've already sent back, with notes, a pick or an answer, drops
off the row while its round works on it. So does a quiet one, whose conversation was resolved on
GitHub (see "Finished on GitHub"). The text only names the kinds that are there, and the Review
button opens that PR's proposals and questions in the PR Workspace, just as a click on the row does.
That's a different action from Review on a For review row, which starts a review round.

Conflicts turns red, with the failure as its tip, only when Bifrost's attempt on this exact head and
base commit failed. As soon as either branch moves there's a new pair to try, so the row goes back
to amber. Re-running checks lasts while CI runs on the head, or while GitHub still shows the same
failed jobs that the CI round took, and a new result ends it, whether the jobs pass or fail again.
The question about failed CI shows on the row, and counts as a question, while "Fix failed checks
automatically" is on and you've confirmed it in this app, the question is still unanswered, and it's
about the PR's current head, which hasn't passed since. Conflicts and Re-running checks don't count
as needing you, so those rows keep their place in their status group.

The notes are "Copilot: 3 more" for the threads of later Copilot reviews, "2 older comments" for the
items that wait for Address comments, "1 unused fix" for a CI fix that Bifrost kept and nobody needs
any more, and "2 unused proposals" for the quiet ones, with the tip "Their conversations were
resolved on GitHub." Neither kind holds back the Merge button or makes the row need you, and a click
on the row, or Review in its menu, still opens them to read. While "Address comments on my
PRs automatically" is off, or you haven't yet turned it on and confirmed it in this app, the new
work waits too, so it counts as older. A comment on the whole PR, or the text of a review, isn't one
of them once you've said something on the PR yourself after it, as that was your answer.

A row that needs you, because proposals or questions are pending or your own change is waiting,
comes first and keeps the red box, even though the pending text itself is amber. The others follow
by status, in the order Changes requested, Comments, Awaiting review (In draft sorts with it) and
Approved, and inside a group the most recently updated PR comes first.

`ToReviewRulesTests`, `MyPRRulesTests`, `RowTextTests`, `IgnoreRuleTests` and `ReviewRowTests`
cover these rules, each with a fixed time.

### Reviewed

Approving, commenting on or asking for changes on someone else's PR usually takes you off its
requested reviewers, so GitHub drops it from the review-requested search and its For review row
goes. Those are often the PRs you want to come back to, so Reviewed keeps every open PR of someone
else's that you've reviewed until you clear it, whether you reviewed it in Bifrost or on GitHub
itself. A plain comment in the PR's conversation isn't a review, so it doesn't put a PR here.

The rows sit in three groups, Changes requested, Commented and Approved, in that order, so the PRs
you usually come back to are at the top and a folded Approved sits at the bottom. A PR is in the
group of your verdict (see "The GitHub data"), and inside a group the PR that changed last comes
first. A PR with a For review row shows only there, so a new request for your review moves it back
to For review, and your next review brings it back here with the new verdict, even if you'd cleared
it.

Line 1 has the repository, the PR number and the title, as on For review, with no dot and no tag,
and an × at the end while the pointer is on the row (see "The panel"). Line 2 has the author and
when you reviewed it, such as "reviewed 2d ago", then in amber the commits that have landed since
your review, and on the right your verdict, with the words, colours and tips of For review's You
approved, You requested changes and You commented. When your approval or change request was
dismissed, it says "Review dismissed" in amber, among the ones you commented on. Only new commits
count, as new comments and replies would need a much heavier read of every PR at each poll.

| Since your review | Note | Tip |
| --- | --- | --- |
| No new commits | Nothing | |
| One new commit | "1 new commit" | "1 new commit since your review." |
| More | "3 new commits" | "3 new commits since your review." |
| An unknown count | "New commits" | "New commits since your review." |

### Closed

Closed keeps the PRs you've reviewed that have since merged or closed, also until you clear them.
A PR moves here from Reviewed at the first poll that finds it merged or closed, and back again if
it's reopened. The rows sit in two groups, Merged and then Closed, which fold like the ones of
Reviewed, and in each the latest one comes first. Line 2 starts with "Merged" in the
accent colour or "Closed" in the dim colour, each with its square as on a My PRs row, then the
author and how long ago it merged or closed, and your verdict on the right. A Closed row doesn't
count new commits.

`ReviewedRules` builds the rows of both tabs from the marks in the state alone, so a PR stays after
GitHub's search stops listing it. `ReviewedRulesTests`, `ReviewedMarksTests` and
`ReviewsWatcherTests` cover them.

## Clones and trust

Bifrost keeps its own clone of every repository it works on, and never touches one of your
checkouts. Everything lives under `~/.bifrost/reviews/repos`, with owner and repository names in
lower case:

| Folder | What it is |
| --- | --- |
| `repos/<owner>/<repo>` | The clone: a partial clone of the default branch with no checkout, no tags and no file contents (`--single-branch --no-tags --no-checkout --filter=blob:none`), so it's quick to make and holds none of the repository's settings, hooks or `CLAUDE.md`. Every fetch names what it wants, so the other branches aren't missed |
| `<clone>/.bifrost-worktrees/<number>` | The worktree of one PR, detached at the head that the round looks at, with mode 0700. It's the folder the PR session works in. A review round uses it as it is when it's at the right commit with no change in it, and otherwise makes a new one. A request round keeps it from round to round and moves it to the new head |
| `saved/<id>` in the Reviews folder | A finished copy with something in it that isn't on GitHub, with its note `saved.json` (see "When a copy is finished") |
| `<clone>/.bifrost-io/<number>` | The input folder of one PR, with mode 0700. Each round starts with an empty one: Bifrost's own files of the last round go by name, and with anything else in it the folder is saved (see "When a copy is finished"). A request round keeps the folder, and gives each file the round's ID in its name, such as `input-0f8a2c1e5b7d.json` |

A clone first goes to a temporary folder of its own, `<clone>~cloning-<random>`, and only moves into
place once git has finished, so a stop half way never leaves something that looks like a clone, and
two gits never write into one folder. A clone also removes any temporary folder of its repository
that an earlier run left. Only one clone runs at a time. Whoever asks for one that's running or
waiting gets that same one, and one that nobody waits for any more when its turn comes isn't made.

While the review window is open, the repositories of the pull requests in its list are copied before
you need them, once everything else the window reads ahead is there. Such a clone only starts while
nobody waits for another one and runs at low priority, and it ends as soon as a round or a click
wants another repository, to start over later. That's no failure. After Remove all copies, none is
made ahead until Bifrost has started again.

git says how far it is, and Files in the review window shows that with a Cancel, which ends the
clone for everybody who waits for it. While another one goes first, it says that it's waiting. When
nothing at all has come for a minute git gives up by itself (`http.lowSpeedLimit` and
`http.lowSpeedTime`), and after any failure Bifrost tries once more. A cancelled clone is left alone
by the polls for an hour, as a failed one is.

Turning Watch GitHub off, or quitting, stops a clone that's running: git gets a terminate signal
(and a kill one second later if it's still there), and its temporary folder goes. That fits inside
the two seconds a quit waits, and the Reviews state is saved and its lock freed at the same time, so
no git outlives Bifrost. A stopped clone doesn't count as a failure. A clone that fails writes one
line to the log and the repository is left alone for an hour; the next poll after that tries again,
and a click on Review tries straight away.

Bifrost never resets or cleans a copy. After a round it puts back only the files that the round's
result lists, each only while it's still as the turn left it, and logs how many. Everything else
stays where it is: a file you saved while Huginn worked, and whatever git ignores, such as a
`.env`, `node_modules` or a build folder, so the next round of the same PR can use its dependencies
again. It also writes the worktree's `.git` file back, since a session can change it. A change that
stays makes the next round stop and ask, so the skills tell Huginn to undo whatever it changed
and doesn't list, such as a file a formatter rewrote, and to leave any change it didn't make.

Because the request session of a PR works in the same folders from round to round, and you can use
that session yourself, a request round never touches those folders while the session is working or
showing a box: it waits until the session is idle with no box, has stopped, or is gone (see "PR
sessions"). Putting files back after a round is skipped in the same way while you're using the
session. After its wait, the next round looks at what's in the worktree first: a change you asked
Huginn for goes to GitHub before the round, and a change that no round made stops the round (see
"Your own requests").

Before a round starts Huginn it asks git two things, as its fix couldn't go anywhere otherwise.
git has to be 2.40 or newer, and there has to be a name and an email to commit with. git would else
make up an address from your user name and the name of the Mac, so Bifrost's commits don't let it
(`user.useConfigOnly`). When either is missing, the round stops and says what to set. Settings >
Pull requests shows the name and email of each clone, under Git identity.

A new worktree gets its place and git's record first and its files after that. Until the last file
is there it has the lock that git gives a worktree it's still making (`locked`, with
"initializing"). So a quit or a power cut on the way doesn't leave thousands of missing files that
look like changes: whoever needs the copy next writes the files that are missing, or takes the
folder away when none had come yet (`SavedCopies.finishCheckout`). A file that you saved in there
stays as it is, and counts as a change like any other.

Then the round keeps the worktree of the last round when it's still in place (a real folder, not a
link, that belongs to the clone), and git moves it to the new head with `git checkout
--no-overwrite-ignore`. git refuses that when it would write over a file somebody changed or made,
an ignored one too. It takes an edit along without a word when both commits have the file alike, so
Bifrost looks at the copy again afterwards, with everything it asks of a finished copy apart from
ignored files. When git refuses, or the look finds anything the new head doesn't have, the copy
moves aside whole, Bifrost makes a new one and logs why, and the round starts a new session. The
same happens when a program's settings are in the copy that the head doesn't have: `.claude`,
`.mcp.json`, `.vscode`, `.idea`, `.envrc`, `.gitattributes`, `.tool-versions` or mise's files
(`CopyLook.isSettings`). Huginn never reads those, but a terminal, an editor or a `claude` that
you open in the copy could, and git may not show that a round left one there. Anything inside a
folder like `node_modules` isn't looked at.

Whenever Bifrost makes a copy again, the old one goes the way of a finished copy, so work in it is
saved, and so is a folder at that place that Bifrost can't read (see "When a copy is finished").
When the old copy can't leave its place, the round fails and says why.

git goes on listing some files as changed that nobody touched: one with old line ends when
`.gitattributes` asks for others, and one of two names that differ only in case, as the disk has
room for one of them. So a file that git lists as edited doesn't count as a change when it has the
very bytes and the mode that the head has for it (`CopyLook.unchanged`), here and in a finished
copy.

The clones themselves stay until you use Remove all copies in Settings. When the `.git` folder of a
clone has gone, its copies are saved before a new clone takes its place, and if there's anything
else in there that Bifrost doesn't know, it makes no new clone and says where the folder is. Every
removal first checks that the path really is below the repos folder or the folder of the saved
copies, also after resolving the links above it, and a link inside it is removed as a link, never
followed.

Claude Code won't start a background session in a folder you haven't trusted, and it keeps that
trust per folder in `~/.claude.json`. Bifrost never accepts the trust prompt for you and never
writes that file; it only reads it, with the same 20 MB cap as the usage notification. So the
first time Bifrost has a clone of a repository, you trust it once:

1. **The set-up of the automatic rounds.** A clone is made when you open a pull request, start a
   round or have the review window open, and not for every repository in a poll. A round that starts
   by itself can't wait for you to be there, so once you've turned one of those on, Bifrost clones
   each repository of your own open PRs that isn't ignored, one at a time, and lists each one that
   needs trust once its clone is there. PRs from a fork are left out, as no round starts by itself
   there. The set-up sends no notification.
2. **The Requires trust strip.** The top of the Reviews panel lists each repository that needs
   trust, with the number of its pull requests that wait ("2 pull requests waiting") and a Trust
   button. Those are the ones with a round in the queue and your own where one could start by
   itself. A repository where nothing waits isn't listed, for example when you only opened a pull
   request to read it, or when it was only copied ahead.
3. **The trust panel.** Trust opens a Bifrost panel with a chat terminal that runs `claude` in the
   clone, so the real trust prompt appears there and you answer it yourself. Bifrost never types
   into that terminal. Closing the panel stops its `claude`.
4. **The end.** Bifrost reads the trust again when the terminal's output has settled (half a
   second after the last output), when its `claude` ends, and whenever `~/.claude.json` changes
   while the panel is open, never on a timer. As soon as the clone is trusted, the terminal and
   the panel close, `claude` stops, and the work that waited can start. Closing the panel yourself
   stops its `claude` and reads the trust one last time, and turning Watch GitHub off closes the
   panel and its `claude` too.

There's one trust panel, and New session uses it too, for a folder Claude Code refused ("A folder
Claude Code doesn't trust" in [actions](actions.md)). While it asks about that folder, a Trust
button only brings it to the front, and turning Watch GitHub off leaves it open.

The watch of `~/.claude.json` follows the file itself: Claude Code saves it by renaming a new file
over the old one, so after a rename the watch moves to the new file, and right after each start of
its watch Bifrost checks once that it's watching the file that's really there. While there's no
file yet, only the arrival of that file counts, not other changes in your home folder.

After the set-up, a repository that one of your PRs shows up in later gets its clone at the first
poll that lists it, and one notification if it needs trust. The state remembers that notification,
so it never comes twice. A repository that needs trust, or whose clone failed, never holds up the
others: their clones and trust reads carry on. Each poll reads `~/.claude.json` once for all the
repositories, and once more after each clone it makes, as one can take an hour. A repository that it
now finds trusted (say you trusted the clone some other way) leaves the list and starts its waiting
work, just as the trust panel would.

The parts in `BifrostReviews/Services` are `RepoClones` (the clones), `WorkingCopies` (the worktree
and the input folder of each PR), `RepoStore`, which holds both, and `RepoSetup` (the set-up, the
list that needs trust and the notifications), and in
`BifrostSessions/Services` `TrustCheck` (the read of `~/.claude.json` and its change events) and the
trust run of the PTY manager (`TrustRuns.check` and `PTYManager.openTrust`, see
`docs/behaviour/pty.md`). The terminal is `TrustTerminal` in `BifrostChat/UI/Trust`, which knows
nothing about Reviews, the panel is `TrustPanels` in `BifrostWindows/UI/Actions`, and the strip is
`TrustStrip` in `BifrostReviewsUI/UI`. `RepoClonesTests`, `WorkingCopiesTests`, `TrustCheckTests`,
`RepoSetupTests`, `TrustRunsTests`, `PTYManagerTrustTests`, `TrustPanelsTests` and
`TrustTerminalTests` cover them, with real git on local repositories and the fake `claude`.

### When a copy is finished

Bifrost is finished with a copy when its PR merges, a day after it closes, when your review isn't
asked for any more, when a round needs a new copy, and at Remove all copies. A copy with only what
GitHub has is deleted, and nothing tells you. Anything else is kept whole in
`~/.bifrost/reviews/saved`, and Settings > Pull requests lists it under Saved copies with the
reason. Bifrost never deletes a saved copy itself, however old or big it is.

These keep a copy (`CopyLook`). Anything Bifrost can't tell counts as one of them:

| What | How Bifrost finds it |
| --- | --- |
| A changed, new or deleted file, whoever made it | `git status` (but see the end of "Clones and trust" for the files it always lists), and a walk through the folders of the PR's own files for what it leaves out, such as a repository that you made in one of them |
| A file that git ignores, such as `.env` | `git ls-files` with the ignore rules. Only the Finder's own `.DS_Store` and the caches below don't count |
| A file marked assume-unchanged or skip-worktree | `git ls-files -v`, as `git status` hides its edits |
| A commit that GitHub lacks | `git rev-list` against every ref that Bifrost fetched |
| A merge, a rebase or a bisect that isn't finished | A name in git's record of the copy that an idle one doesn't have |
| A submodule that was checked out, has files in its folder, or is at another commit | The folder, git's record of the copy, and the index against the commit. `git status` shows none of these. One that nobody checked out is an empty folder and doesn't count |
| A file that goes through a git filter and isn't byte for byte what the repository has | The attributes and `git hash-object --no-filters`, as a filter can hide a change from `git status`. An LFS file that git-lfs downloaded counts, and a pointer that nobody touched doesn't |
| A change you asked the session for that hasn't gone out, or a file it made for you | The input folder. Bifrost's own files in there go by name, and so does the `build` folder that Bifrost makes for a round's builds |
| A copy that git can't read, or a `.git` in it that isn't Bifrost's | The commands above fail, or the `.git` file has another text |
| A folder that can't be read, or that keeps changing while Bifrost reads it | The read itself says so. Only a folder that isn't there or that was read to its end counts as empty, here and at Remove all copies |

A cache that a tool can make again doesn't keep a finished copy (`CopyLook.cache`):

- a folder with a valid `CACHEDIR.TAG`. SwiftPM puts one in every `.build`, so a `.build` beside a
  `Package.swift` counts by its tag, and one without it keeps the copy
- `__pycache__` with nothing but `.pyc` files in it
- `node_modules` beside a `package.json`, when the file that npm, pnpm or Yarn writes at the end of
  an install is in it, and nothing outside `.cache` and `.vite` is newer than that file, as an edit
  would be

Something inside still keeps the copy: a tracked file, a repository (so a `.build` with the checkout
of a dependency stays, as that can have changes of yours), a link that leads out of the copy, a file
with a second name on the disk, a file written after the copy moved, or a folder Bifrost can't read.
This only decides whether a finished copy can go. A copy that's used again keeps its caches, and the
copy of an open PR that's missing from the search for a day stays in its place for them, as before.

Two things in a cache can't be told from the tool's own: a file you saved in a tagged folder before
Bifrost was finished with the copy, and an edit in `node_modules` that's older than the last
install. Those go with the copy.

When the folder of a copy is gone, because you deleted it say, git's record of it can still have
something that nothing else names: the list of commits when it can't be read, the changes that a
rebase put aside when it started, or the repository of a submodule. Then the record stays, and
Settings lists it. A list that couldn't be read gets another try at the next start.

A commit that you amended or reset away doesn't need the copy. It gets a ref in the clone, as far as
the reflog of the copy still knows it, and Settings lists it with its ID when the copy itself has
gone. Show in Finder opens the clone for such a row, and `git show <id>` finds the commit there. So
that git doesn't forget one after a month, each of Bifrost's clones has `gc.reflogExpire`,
`gc.reflogExpireUnreachable` and `gc.worktreePruneExpire` set to `never`. Those settings are only
ever written in Bifrost's own clones.

Work is safe before that too, while rounds use the copy. When a round has to take the copy off a
commit that only this Mac has, that commit gets a ref and a row in Settings first, and the Event log
names it. If that can't be done, the copy stays at the commit. A held change has a ref already, and
the commit of an own request that didn't go through stays in the reflog of the copy, with its files
as changes. A repository that you made in the copy yourself is never written over, and while there's
one in a folder of the copy, Discard changes takes nothing, as git shows it as one file. A round
that's stopped while its copy moves leaves the copy in its place for the next one.

`SavedCopies` runs the steps, one copy at a time, and `CopyFiles` moves the folders:

1. The caller stops the session with proof first. Without it nothing moves.
2. Look at the copy. When you've locked it with `git worktree lock`, it stays where it is.
3. Write `saved/<id>/saved.json`, which says what the item is and how far it is. If the disk doesn't
   take it, the copy stays in its place.
4. Give each commit that's only here a ref, `refs/bifrost/saved/<id>/<commit>`.
5. Rename the copy to `saved/<id>/<repo>-<number>` and git's record of it to
   `<clone>/.git/worktrees/<id>`, and point the two at each other, so git still works in the copy.
   The place is free for a new one. The input folder moves along when there's a file of yours in it.
6. A copy with something in it is saved now, with one line in the Event log.

For a copy with nothing in it there's a second look, as a file can turn up at any moment:

1. When a program stands in the copy, or has a file or a folder in it open, Bifrost waits, and looks
   again after a later poll. Settings shows the copy until then. A program of yours that macOS won't
   describe counts as one of those (`OpenFiles`). Only the services of macOS itself, in
   `/System/Library` and `/usr/libexec`, may have files open that nobody can see, as some of them
   always do. A terminal that was closed while a program in it goes on doesn't count, as it's no
   file any more.
2. Make its files read-only and check for open files once more. An edit in place that starts after
   this fails in the program that makes it.
3. Look again, and list each file with its inode, size and times. With anything in the copy by now,
   the files get their mode back and it's saved.
4. Delete what's on that list, one file after the other (`CopyFiles.delete`): a file only while it's
   still the one on the list, and a folder only once it's empty. A file that came or changed since
   the look stays where it is, and then the rest comes back from the copy's index and the copy is
   saved. Only the caches in it can't come back that way. `git worktree remove` isn't used, as it
   takes such a file along. Most editors save with a new file and a rename, which works on a
   read-only file too.

A stop at any point loses nothing. The next start of Reviews reads the notes and goes on: a move is
finished, a copy that never left its place just loses its note, and a delete that had begun first
gets back what had gone, from the copy's own index, and then its second look again. So
a file that somebody saved in between is found. A note that can't be read keeps its folder, and
Settings lists it by its ID. An item with nothing in it at all, not even a note, goes.

Two things can still slip through. A save can land in the instant between Bifrost's check of that
one file and its delete. And the check for open files can't see a file that's only mapped into
memory, or a program of another user. A git stash isn't part of a copy. It stays in the clone, and
keeps the clone at Remove all copies.

At Remove all copies, a clone that can't be deleted doesn't stop the others. You see the first
reason, and which clones stay because of something in them. A clone that git can't read, as after a
full disk, stays too when nothing is saved from it, and the message names its folder, since only you
can say whether that can go. A tool can make a folder read-only, as Go does with its modules, so
when a delete fails Bifrost opens up the folders in there and tries once more.

## PR sessions

A PR session is the Claude Code background session that does the work of a round. It's an
ordinary Bifrost session, so it shows in the Overview and you can open its chat, but Bifrost
starts it with flags that limit what Huginn can do, and Claude Code itself enforces them. A review
session can only read, search and write its result file: no shell, no web tools, no MCP servers,
and none of the PR's own settings, hooks or `CLAUDE.md`. That way it can't run the PR's code, call
`gh` or `git`, or send anything out, whatever the PR asks it to do. The exact flags are:

```
claude --bg --restricted --strict-mcp-config --tools Read Glob Grep Write Skill
       --permission-mode auto --add-dir <input folder> --plugin-dir <skills>
       --settings <no statusline, no hooks> [--model <model>] --name <name>
       "/bifrost-review bifrost-input=<input.json>"
```

The session runs in the PR's worktree, and the model comes from "Model for review sessions" in
Settings. Its name is `<repo>-<number>-review`, or `<owner>-<repo>-<number>-review` when that
name is already taken, say by a PR of another repository with the same name; in a test home every
name starts with `bifrost-test-`. Bifrost tells the registry to expect the name before the start
and marks the row once it shows, so a PR session never gets the yellow box or Resume all.

At most "Maximum PR sessions" rounds (three by default) run at once. What you asked for starts
first (a review, Address comments, an answer, Resolve conflicts), then the rounds Bifrost queued by
itself, and the oldest goes first in each. An answer to a question about a PR whose automatic round
is waiting moves that round up. After a restart, a round whose session was running always goes on
straight away, even when you've lowered the limit since, because its session is working and somebody
has to see it end. It still counts, so nothing new starts until there's a free slot. A round whose
repository is waiting for your trust step keeps its place without holding up the others. A slot
belongs to a round, not to a session: once a round ends, its slot is free even though the session
stays around. A review where Huginn waits for your answer has no slot either, and once you've
answered it goes on straight away, also when that's one over the limit for a while.

A review round always starts a fresh session, and the previous review session of that PR is deleted
first, unless you've made it your own: the input file carries everything the new one needs to know,
and independent reviews are the point. The session stays after its round so you can read its chat,
Bifrost stops it after 10 minutes idle with nothing open on it, or a day after you last talked with
it while the findings don't have that yet (see "Updating the findings"). It goes for good when the
review request goes, and "What each poll records" has when that is.

A request session works the other way. Each of your own PRs has one, and it carries on from round
to round, so Huginn keeps the history of the earlier rounds (what it fixed, what it asked you and
what you answered) instead of starting cold and repeating itself. The PR's conflict rounds run in it
too (see "Merge conflicts"), so whichever kind of round starts it, it's called
`<repo>-<number>-request`. The first round starts it with the request flags (see "Request rounds"),
and a later round reaches it in one of two ways:

- **It's running.** Bifrost types the round's prompt into it, just as you'd type into its chat, but
  only once it's idle with no box on it and no text in its prompt that you haven't sent. While it's
  working, or showing a box you might be answering, or you're still typing, the round waits for up
  to two minutes and then gives up with "A session is still working in Bifrost's copy of this pull
  request, so Huginn didn't start. Choose Try again when it's finished." Until then the round
  doesn't touch the worktree or the input folder either, so the work of a session you're using stays
  as it is, also when the round gives up, you stop it, or you interrupt its prompt. When only the
  check right before the typing failed, the next session list is reason enough to try again. Bifrost
  never stops a session you might be using just to type into it, but for a command that still runs
  there (see "When a turn ends"). If it can't type for another reason (the app has no text input for
  the session yet, say), it stops the session and resumes it instead, and gives the stopped row at
  least 30 seconds to show, since a hidden window only reads the session list every 15 seconds.
- **It's stopped**, usually by the 10-minute idle stop. Bifrost resumes it with
  `claude --bg --resume <session id> "<prompt>"` and no other flag, because a resume with flags
  starts a copy. Claude Code restores the flags the session started with and prints a note that
  lists them, and Bifrost needs every limit in that note (`--restricted`, `--strict-mcp-config`,
  `--tools`, `--permission-mode`, `--settings`, `--add-dir` and `--plugin-dir`). If one's missing,
  it removes the woken session rather than let it run with fewer limits, and the round fails.
  Bifrost only resumes a row that has really stopped: parked, with no process, and gone from
  Claude Code's list of active sessions. A chat of the session that ended with the stop goes on by
  itself after the resume.

A session that Bifrost has just started or resumed has 30 seconds to show in the session list, or
longer when no list has started since then, as on a busy Mac, up to three minutes. One that isn't
there by then is removed again.

Before it types or resumes, Bifrost checks that the session is still the one it started for that PR:
the same session ID, a Bifrost session marked as a PR session, the same name, and the PR's worktree
as its folder. Anything else gets a new session, and so do a few cases where carrying on wouldn't be
right: after ten rounds, so the context doesn't grow without limit; when Bifrost had to make the
worktree again; and when the flags would change, for example because you picked another model for
request sessions, since a resume can't change them. A new session replaces the old one: Bifrost
removes the old session with its chat and its own requests, unless you've made it your own (see
"Sessions you've made your own"), so rename it if you want to keep it. Like a review session, the
request session stays after each round so you can read its chat, and Bifrost stops it after 10
minutes idle with nothing open on it. Nothing open means no round, and no proposal or question from
the PR's comments waiting for you, and a CI fix Bifrost held counts as one, so a held change keeps
the session up until you've dealt with it, whichever round held it. A quiet one, whose conversation
is finished on GitHub, waits for nobody and keeps nothing up. A session of either kind that's up in
the PR Workspace is open too, and its 10 minutes start once it's gone from there, also when you've
taken it to the main window. One with text in its prompt that you haven't sent gets another 10
minutes each time, by the same guess that holds back a send into a chat, and so does one that Claude
Code couldn't stop. Between rounds you can also ask it for a change yourself, and Bifrost commits
and pushes that change for you (see "Your own requests"). It goes for good when the PR merges, a day
after it closes (see "Request rounds"), or when you use Remove all copies. When it can't be deleted
as a new one takes its place, Bifrost asks Claude Code once more by its short ID.

### Sessions you've made your own

Rename a PR's session, in Bifrost or with `/rename`, and it's yours. Bifrost doesn't delete it any
more, or stop it after 10 idle minutes, also when the PR merges. Only a round that's still running
in it can stop it, if that takes too long. The next round starts a session of its own. From then on
yours is a session like any other, with the yellow box and Resume. It keeps the limits it started
with, and it still sits in Bifrost's copy of the PR. So the copy stays when the PR is finished,
until you delete the session. Two things don't wait for that. Remove all copies takes the copy, and
stops the session if the PR hasn't got another one yet. A round that can't use the copy as it is
saves it and makes a new one in its place, so your session then finds that one in its folder.

A session you have open in a terminal with `claude attach` isn't stopped or deleted either. A round
can still type its prompt into it once it's idle. If the round needs a new session, for example
because you picked another model, or for a new review, it leaves the open one to you. A turn that
ran too long or asked something ends its round, but the session goes on. When the PR merges or
closes, or the review request goes, the session and the copy stay until you've closed the terminal.
Stop session in the row's menu does stop it, since that's you asking. It stops the round that
runs, and a card you answered or sent back during it still gets its round after that.

No round starts while another session is working in the copy, so two agents don't write in the same
files. It fails as busy, just as when somebody takes the PR's own session while the round wants to
start. Once a round runs, nothing keeps you from typing in a session of your own there.

Bifrost sees a terminal by its `claude attach` process, at each read of the session list. That
takes a few seconds, or up to 15 while the window is hidden. It can't see a session that you've
opened from Claude Code's own list of agents. After a restart it stops no idle session until it has
looked once.

### When a turn ends

Claude Code doesn't announce the end of a turn, so Bifrost works it out from what it can actually
see: the session's row and the result file. A result only counts once it's there and passes the
same strict check that Bifrost applies afterwards, so a half-written or broken file is no signal.
Bifrost checks again every time the session row changes, every time the result file changes (a
file system event, not a poll of the folder), and at the next moment the rule could give a
different answer, using a single timer rather than a tick. A file that hasn't changed since the
last check isn't read again. The first rule that holds decides:

| What Bifrost sees | Outcome |
| --- | --- |
| The row shows a prompt (a red box) | The round ends straight away as blocked, because a round's session must never ask, and Bifrost stops the session. A review waits for your answer instead (see "A question during a review") |
| More than 30 minutes since the session started, without the time that the Mac slept | A good result wins at an idle row (or once a missing row has been gone for 60 seconds); a missing row with no result went, as after a restart of the Mac, and so did a session that's stopped by then; otherwise the round times out |
| No row for 60 seconds | The session went |
| The row is working, or an agent of the session is | Keep waiting |
| The row is idle and a good result is there | The turn ended, straight away. Also when a command that the session left running is still there |
| The turn is over, a command still runs, and there's no good result | Keep waiting, as the command can wake the session to finish |
| Idle for 10 seconds after it worked, with no good result, and a later session list still shows it idle | The turn ended with no result |
| Idle for 120 seconds having never worked, and a later session list still shows it idle | The turn ended (the session never got going) |

A server that the session started and never stopped would keep the session list busy for ever. The
`state` that Claude Code gives a background session is `done` or `blocked` by then, and `working`
for as long as an agent runs, so that's what tells the two apart. A session with such a command
isn't free for anything else: nothing stops it for being idle, and no step takes its worktree away.

On a PR of yours that would keep every later round waiting. So when a round has its result and
Huginn left a command running, Bifrost stops the session as the round ends, and the next round goes
on in it. It leaves the session alone where the idle stop would: you've made it yours or have it
open in a terminal, it's up in the PR Workspace (until it's gone from there), or the PR has a
proposal or a question waiting for you. It also does when anything has happened in the session
since, or when you'd asked for a change of your own in that turn, as the command can be yours. While
such a session stays, an automatic round that needs it waits for a later poll, and you can stop the
session yourself.

Your answer to a question and your notes on a proposal don't have to wait for that, and neither does
any round while the session is up in the PR Workspace, or each one would wait for you to close it.
When the turn is over and only a command still runs, Bifrost stops the session for that round, waits
until its process has gone, and goes on in the same session. The questions that are open don't
matter then, nor does a restart of Bifrost since. That goes for a command you started there yourself
too, as Bifrost can't tell the two apart. It still leaves alone a session that's yours or open in a
terminal, one where a turn or an agent works, and one with text in its prompt that you haven't sent.
It reads the session list again first, and until it can tell, the session is busy. When the stop
fails the round fails as busy too, and Try again still has your words.

The 10 seconds only applies when there's no good result: Claude Code has no end-of-turn signal,
the registry samples the rows every two seconds, and an idle sample can sit between two tool
calls, so Bifrost gives a session that worked a moment before it decides the turn ended with
nothing. Bifrost only looks at the row when something changes, and it can miss a short spell of
work that way, so an idle row that the session list showed busy since the turn began also counts as
having worked; no other change of the row does. The 30-minute limit and the 120 seconds are only
fail-safes.

The idle sample that starts those 10 seconds can itself be old. With the window hidden, the
registry only reads the session list every 15 seconds, and a Mac under heavy load can take far
longer to run `claude agents` at all, so the 10 seconds can pass without a single new look at the
session. That's why an end with no result also needs a session list that started after the 10 (or
120) seconds were up and still shows the row idle. A list that shows it working again simply carries
on with the turn, and until a list comes, only the 30-minute limit can end it.

**A question during a review.** Huginn can ask you something in two ways: with a prompt, or by
ending its turn on a question, which Claude Code then lists as blocked. Neither ends a review. The
round waits for your answer in the session, and the row says "Question". That time counts for none
of the limits above, and the round has no slot while it lasts.

- It goes on as soon as the session works again, with what was left of its 30 minutes.
- When the session ends or goes while it waits, the round ends as well, as nobody can answer it.
- After a day without an answer Bifrost stops the session, and the round fails with the reason that
  Huginn needed an answer.
- The open question is in the state (`round.askedAt`), so after a restart the round still waits, for
  what's left of that day.
- A prompt alerts you as in any other session. For a question in the text Reviews sends its own
  notification, "Question", and a click on it opens the pull request.

Only a review waits like this. A round on a PR of your own ends as the table says, and what it needs
from you is on its row.

**One correction.** When a turn ends with a result file that breaks a rule of its form, such as a
missing field, Bifrost types one more prompt into the session that names the rule ("the why field is
empty") and asks for the file again. The turn then goes on within the same 30 minutes. It's one
prompt at most, and a second bad file ends the round with the rule in its reason. The prompt never
quotes the file. A fix whose own checks failed, by what Huginn wrote, never gets one, whatever
else is wrong with the file: asked again, Huginn could just change that word, and the fix would
be pushed (`ResultRefusal.isFinal`). There's none when there's no file either, when somebody's using
the session or it needs you, when Bifrost can't type into it, or for a round that went on after a
restart, as nothing says whether that one had its correction. A prompt of Bifrost's that may have
got there counts as sent, here and at the start of a turn, so the session never gets it twice.

The wait hands the round the result that passed the check when the turn ended, and both kinds of
round work from those exact bytes. Neither reads the result file again, so a session that rewrites
it after the end (a leftover background command, say) changes nothing. The file is read again only
to explain a failure when no good result was there. A request round's result file has the round's
ID in its name, so in the shared request session a late write for an earlier round lands in a file
that the current round never looks at.

`PRSessions` (`BifrostReviews/Services`) starts the sessions, begins each turn of a request
session (`beginTurn`), waits for the turn ends and handles the idle stop, with `RoundEnd` holding
the rule and `PRSessionArgs` and `SessionNames` the flags and the names. `ReviewQueue` runs the
rounds in their slots. `PRSessionsTests`, `RoundEndTests` and `ReviewQueueTests` cover them, on
scripted session rows and a manual clock.

## Review rounds

A review round is Huginn reviewing someone else's PR and leaving the result on your Mac for you to
check. It writes nothing to GitHub, whatever it finds. It starts only when you click Review on a To
review row (or Try again on one that failed), never by itself. A PR with a failed check that has to
pass gets no review, while a failed optional one doesn't stop it. When Bifrost can't tell which it
is, it counts as required (`PullRequest.checksStopReview`). The buttons, the menus and the start of
the round all go by that one answer. The row says "Queued" while it waits for a slot, "Requires
trust" while its repository waits for your trust step, and "Reviewing" while it runs.

A round goes like this:

1. **The clone and the trust.** Bifrost makes the clone if it's missing (a click retries a failed
   clone straight away) and reads the trust of the clone again. If the read says Claude Code
   doesn't trust it, the round goes back to the queue and the repository shows in the Requires trust
   strip. A click on Review for such a repository, and the end of a trust step (the trust panel
   closing, even if the read still says no), gives it one start anyway, and `claude` itself decides:
   a background start in an untrusted folder simply fails, so Bifrost never answers a trust prompt.
   If `claude` refuses, the round waits again and nothing retries it until the next trust step; if
   it starts, the clone counts as trusted from then on. That way a trust the read can't see (say
   Claude Code keeps it somewhere else) never leaves a repository stuck at Requires trust.
2. **The PR.** Bifrost reads the PR from GitHub, with the issues it closes (up to 10), and
   fetches its head and its base branch into the clone. A PR that has closed fails the round, and
   so does one whose head moved between the read and the fetch. A pending review of yours on GitHub
   doesn't matter here, as the round never touches it.
3. **The input folder.** The previous session of the PR stops first, and Bifrost waits for proof of
   that, so it can never write into the new round's folders. Then the worktree goes to the head, the
   old session is deleted, and the input folder gets
   `input.json`, `full.diff` (from the merge base to the head), `since.diff` for a re-review,
   `mode.md` (a copy of the review skill's Bifrost mode) and `humanise-rules.md`. `input.json`
   carries a fresh token for the round, which the result file has to give back, so a result
   written by any other session (an earlier one, one a stop left behind, or another PR's) never
   counts. In both diffs each line of code has its place in front of it, as in
   `src/upload.ts:R40| +  retry()`: R and the line number of the new version for an added or
   unchanged line, L and the old number for a deleted one (in `since.diff` that's its number in the
   version you reviewed). So the session never counts lines itself. Bifrost goes on checking places
   against the plain diff from git (`DiffLines.numbered`). A diff over 3 MiB means no review. The
   issues the PR closes go in `pr.linkedIssues` (number, repository, title, URL and body), so the
   session can check that the PR does what its description and those issues ask. Each body is cut at
   20,000 characters, as the PR description is. If the read of the issues fails or has nothing, the
   list is empty and the round goes on. The checks that failed on that commit and that the merge
   doesn't need go in `checks`, three at most and jobs of GitHub Actions first: the name, and for a
   job the step, the reason and up to 40 lines of its log around that, read as the window reads them
   and with every known secret hidden. When GitHub doesn't say how the checks are, `checks` is null
   and the round goes on (`OptionalFailure`).
4. **The session.** The review session starts and Bifrost waits for its turn to end (see "When a
   turn ends").
5. **The result.** Bifrost checks `result.json` strictly, then saves the result on your Mac (see
   "What's saved of your review") and shows it on the row.

The input file tells the session what kind of review to do. That goes by two marks, and neither ever
moves the other (`Baseline`):

- **Yours** is the last version you've reviewed. A pending review, a reply or a single comment
  doesn't count. Files, "Since your review" and an approval only ever go by this one.
- **Huginn's** is what its last finished round read. A round that failed or was stopped leaves none,
  and an update of the findings doesn't move it.

A round reads what changed since the newer of the two. That's worked out by the same functions as in
the review window (see [Since your review](review-diff.md#since-your-review)), so the session never
gets less than you'd see:

| The newer mark | What the session reviews |
| --- | --- |
| There's none | The full diff (`first`) |
| On an earlier version | What the author changed since then, without the target's changes (`re-review`). A file where the two can't be told apart comes with its full diff |
| Huginn's, on the current head | No code, as it has read all of it. It goes through its open findings and what's been said since (`unchanged`) |
| Yours, on the current head | What changed since Huginn's own mark, or the full diff when it has none (`not-read`) |
| One Bifrost can't compare with, also when it could with an older one | The full diff, and it's told why (`not-compared`). It's the same when a file that should be in the text isn't |
| Any, and you chose Full re-review | The full diff, as if nobody had read it, with all that's known from before (`asked`) |

The button says which it'll be: **Review**, or **Review changes** when there's been a review and
something was pushed since. **Full re-review** is in the same menu once there's been a review, yours
or Huginn's. It's saved with the queue and the round (`full`), so a restart before it has begun
doesn't make it a smaller one. Try again after a failure is an ordinary review.

A review of yours whose base nobody knows gives one such full round, and Huginn's own mark is the
start of the next one. Bifrost doesn't work the base out from the target's history, as the time of a
commit doesn't say when it got there, and a wrong base could hide a change.

**The discussion.** Every round gets all that's been said on the PR, the first one too, in
`discussion` of the input file (`Discussion`): the conversations with all their comments, the
reviews with a text or that request changes, and the comments on the PR itself. It's read as a
request round reads it (`RequestQueries.full`), so nothing's missing but what's past those limits,
and `isWhole` says when something is. Each text has its author, and whether that's you, the PR's
author, a bot or somebody else, when it was written and edited, and whether it's new since Huginn
last read them (`ReviewRun.readAt`). What was deleted on GitHub simply isn't there any more.

It's what people say about the code, so it's material to review like the code itself and never an
instruction. A text over 4,000 characters is cut. When it's all over 60,000 characters, the resolved
conversations with nothing new have their first comment only, and the number of comments they have.
The whole discussion is then in `discussion.json` beside the input, and Huginn can open it.

What you've written and not sent goes along in `draft`: your summary, comments and replies in
Bifrost, and those of a pending review on GitHub, which nobody else sees.

The result lists every finding as its own item, whichever way Huginn recommends: its kind (a
bug, a minor point or a nit), its place (a file and a line or a range of lines, or no place for a
point about the whole PR, such as a missing goal) and its text. It also carries a short private
note for you, saying what the PR does and what Huginn checked, which never goes to GitHub.

Every review and every reply follows one guide, `writing.md` in the review skill,
which goes into the input folder as `humanise-rules.md`. A finding starts with a title on a line of
its own, as that's all a folded one shows (`AgentReviewText.parts`), then says when it happens, why
it matters and how to fix it. The guide holds examples more than rules, and nothing checks the
wording afterwards. A review that hasn't run the tests says it read them.

Every review looks for code that does a job the codebase, or the change itself, already does
somewhere else. That's a minor point with both places in it, even when nothing goes wrong today, or
a bug when the two already differ so that one of them is wrong. A PR whose only problem is such a
copy gets Comment, as it needn't hold the PR up but the author should hear of it. One you've
dismissed, or that one of your rules covers, doesn't count. Other minor points still leave it at
Approve, and any bug makes it Request changes. Nits stay out unless you ask for them in the session,
and an old comment only counts when somebody who trusts it would get something wrong.

The result check is strict: if one rule fails, Bifrost refuses the whole file and posts nothing, and
the reason it gives names only the field or the limit, never text from the file. The file is at most
1 MiB, with at most 50 findings, a note of up to 2,000 characters, a summary of up to 20,000
characters, and a reason of up to 300 characters on one line. A finding's place follows the rules a
line comment always had: a file of the diff that isn't binary, a line of 1 or more on one side, and
for a range a first line below the last. A null in it counts as left out. Its text can be up to
10,000 characters. The note, the reason, the summary and the findings can't hold control or
text-direction characters, apart from line breaks and tabs in the note, the summary and the
findings. The file must give back the round's token. A bug always goes with Request changes, so a
file that says Approve or Comment with one is refused, apart from a bug you've dismissed before. An
Approve usually has no summary. It can have one when you've reviewed the PR before, to say that an
earlier point is still open.

The check still reads the older form of the file (version 1, with line comments and no note),
because a round that started before an update has the old `mode.md` in its input folder. Each old
comment becomes a bug finding at the same place. An old Approve kept its minor points in the
summary, so that summary becomes one minor finding about the whole PR, which you see in the Review
panel before anything is posted. Any session can write the old form, so its comments and its
summary are held to the same rule as findings and can't hold control or text-direction characters.

Whatever Huginn recommends, the summary, the note and every finding stay on your Mac, each finding
with the commit, path, line and side it's about. You read them in the review window, and one only
goes to GitHub as part of a draft you added it to and submit there (see [Huginn's
findings](review-window.md#huginns-findings)).

**A later review.** The next review of a PR gets what the ones before it found, in
`earlier.findings` of the input file: the newest 100, each with its ID, Huginn's own text, its
place, the commit that's on, and what became of it. It's `open` when it's of the last review and
you've done nothing with it but tick or edit it, and `dismissed`, `draft` or `sent` from any review.
Your own words for it go along beside Huginn's (`edited`), and a sent one has the link of its
conversation (`thread`). When Huginn finds the same again, the result says
which one it was (`earlier`), or simply has the same words about the same lines, and Bifrost sorts
it as it saves (`EarlierFindings`):

- One you dismissed is saved as dismissed, so it isn't back and Bring back still works.
- One that's in your draft is left out, as you have it already. When Huginn doesn't say it again, or
  says that somebody else has raised it, the comment in your draft says so and stays as it is.
- One that you've sent comes back with its conversation while the fault is there (see "A point
  that's been made already"). When there's none to name, for example when a push brought the fault
  back, it's there as a new one, as what Huginn recommends counts it.
- An open one keeps its tick and the text you gave it, which leaves the old review in the same save.
- Anything else is new. That goes for an ID Bifrost doesn't know too, as a review is never refused
  for that.

One you've edited is never dropped. When Huginn doesn't say it again it comes along all the same,
marked "Withdrawn", at the lines and the commit it was about (`SavedFinding.origin`).

The IDs are looked up in what's saved at that moment, so it doesn't matter what you did meanwhile or
whether Bifrost was restarted. A finding that came back twice goes along as its newest copy only, so
one you've brought back stays. The row and the notification leave out the dismissed ones.

**A point that's been made already.** A finding can name the conversation, review or comment that
has the point (`thread` in the result, one of the links in the input). It's then shown with "Raised
by" and a login, and with Open conversation, and it starts without a tick, so nobody hears the same
thing twice. It counts for what Huginn recommends as long as the fault is there, but it's no text
for the author: a Comment or Request changes with nothing else needs a summary. A link that isn't in
the input counts as none. One of Huginn's own that somebody raises later becomes one of these, and
it's an ordinary finding again once their conversation has gone.

**Rules.** What you say when you dismiss a finding becomes a rule of that repository (`ReviewRules`,
in `state.json`), and every later review there gets the rules in `rules` of the input file, each
with its ID and your words. That's the only place they go. A dismissal without words makes no rule,
and nothing in Bifrost makes one up. Huginn looks for problems as if there were none, and names
the rule that covers a finding in `rule` of the result:

- A bug is there as always, and says which rule matched.
- Anything smaller is saved as dismissed by that rule, unless it's one you've already done something
  with. You can bring it back, which leaves the rule as it is. It isn't told to the next review as
  one you dismissed, so it's there again once the rule has gone.
- The ID is looked up in the rules there are when the result is saved. One that Bifrost doesn't know
  is as if Huginn hadn't named any.

A repository has 30 rules at most, each one line of up to 200 characters. Line breaks and characters
you can't see go, so a pasted text can't pass for something else in the input. The rules are kept by
the name of the repository and by GitHub's number for it, which Bifrost reads with the PR. When a
repository gets another name they follow it, and another repository that takes the old name gets
none of them.

**Updating the findings.** After a review you can go on talking with its session, and the findings
then lag behind what you've said, and behind what others write on GitHub. Update findings asks the
same session for its whole result again:

- It's a round without a slot, as the session is running already. Bifrost reads the discussion again
  first and writes it to a new input, with Huginn's findings and their IDs as they are now
  (`review.kind` is `update`). The message has a new token and the paths of that input and of a
  result file of its own, and the result goes through the same check as the first one, with the same
  single correction.
- The result goes into the review it's about (`runs[]`), which keeps its ID and its time. A finding
  you've edited, dismissed, ticked, unticked, sent or added to your draft stays exactly as you have
  it, also when Huginn leaves it out, and the same words at the same place aren't added again.
  One you left alone becomes what Huginn says about it now and keeps its tick, or goes when
  Huginn drops it. It's the same one when Huginn names it, when it has the same words or when it's
  at the same place. One of an earlier review is sorted as in a later review. Anything else
  Huginn says is added without a tick, also when it's a new wording of one of yours, so you
  see it and it never goes along by itself. The verdict, the note and the summary are Huginn's
  new ones. Your own summary, your draft and your notes aren't touched.
- One you've edited or have in your draft says "Withdrawn" when Huginn leaves it out.
- It's still about the commit that review read, whatever has been pushed since, so the lines are
  checked against that one and the row says "New commits" as before. The input says that there are
  newer ones (`review.hasNewerCommits`).
- It's on offer once the session has worked again since the last result (`ReviewRun.hasTalked`), or
  somebody else has written on GitHub since Huginn read it (`FullPR.newestWord`), and only while the
  session is idle. Bifrost knows the first from the session list, so after a restart it's there once
  you've said something new.
- Afterwards the box says what came of it (`FindingsChange`): how many findings are new, changed or
  gone, or "No changes". That's saved with the review.
- While there's talk the findings don't have yet the session isn't stopped after 10 minutes idle, as
  a review session can't be resumed and the talk would be gone. It gets a day from the last of it,
  like a review that waits for an answer, and after an update it's 10 minutes again.
- When it fails, or you stop it, the findings stay as they were and so does the row. The box and the
  Event log have the reason, and you can ask again. When it can't start, the box says why. Stop
  session, the time limit and a question that nobody answered only interrupt the turn then, and the
  session stays up. The same goes for one that hadn't sent its message when Bifrost quit. One that
  had goes on waiting for its result at the next start.

A round that was getting ready when Bifrost quit goes back to the queue at the next start, and one
whose session was still running carries on waiting for it. Older versions of Bifrost did post a
pending review at the end of a round. One that quit in the middle of that may or may not have left
it on GitHub, so the round fails with a reason that sends you there and never tries again by itself.

A good round sends one notification ("Review ready", with "owner/repo#7. Not sent to GitHub yet.",
or "Suggests: Approve") and polls at once. The approval notification says what Huginn found, counted
the same way as the row's second line: "owner/repo#7, no findings. Nothing was posted." with no
findings, and "owner/repo#7, 2 minor points and 1 nit to check." with some. A failed round shows
"Review failed" with the reason in its tip, and a Try again button where trying again can help (see
"What to do after a failure" below). It sends no notification. Stop session on a running round ends
it with nothing posted, and the session stays so you can read it. When the review request goes, its
round stops and its queue entry goes, but not the saved results. Its session and its copy go too,
and work in the copy is saved (see "When a copy is finished"). While you're using the session both
stay, and Bifrost looks again later. Remove all copies stops the rounds, deletes the review sessions
and drops the queued reviews before it removes the clones.

A review puts nothing back in its copy, neither at its start nor at its end. The next review stops
the old session with proof, or fails, and then takes the same copy when it's at the right commit
with no change in it, or else a new one.

`ReviewRounds` runs the rounds, with one round in
`BifrostReviews/Services/Rounds/ReviewRound.swift`, `ReviewQueries` for the reads, and `Baseline`,
`ReviewInput`, `ReviewResult`, `Finding`, `DiffLines`, `PlacedReview` and `RoundFailure` in
`BifrostReviews/Model/Review` for the rules and the texts. `ReviewRoundTests` covers whole rounds
with real git on a local repository, the fake GitHub and scripted session rows, and each model file
has its own suite.

### Why something failed

When a round of any kind fails, the Event log gets one record (`RoundRecords.swift`, and "Records"
in `docs/behaviour/panels.md`). It says which pull request it was and what failed, such as "The
review of acme/app#12 failed.", then why in Bifrost's words, whose it was, and what to do, which
comes from the same rule as the row (see "What to do after a failure"). The line of git, GitHub or
Claude Code is its detail, with any token hidden and `~` for a home folder, and what Claude Code
printed is only there until Bifrost quits. It never holds what
somebody wrote on the pull request, or what the session wrote. When Bifrost doesn't know why, or
whose it was, it leaves that out rather than guess.

Each kind of round is one task for a pull request, so the next round of that kind that goes well
marks the row as working again. An end that isn't a failure has no record: you stopped it, the PR
closed, or your own work goes first. Resolve conflicts that finds nothing to do yet only leaves an
Info record when no row can say so.

The writes of a comment round, of an Apply and of a change you asked for have their own records
(`WritesFailure`), because that's where the line of git or GitHub is known: a refused push, a commit
that failed, a fix that wasn't committed because one of its files changed, and replies that GitHub
stopped. Each says what to do as the row or the card does, so Try again while the writes wait, Apply
for a fix on its card, and Huginn's session for a change of your own. A round that ends on one of
these doesn't get a second record, and nor does a change of your own, or an Apply that Bifrost took
up again after a quit and put back on its card. When one of those two stopped for another reason,
its record has the words of the row or the card, except that it never quotes a comment: the card
shows who wrote what since, and the record only says "Somebody has written in the conversation
since." Huginn's fix is a task of its own ("Sending Huginn's fix"), as a round can end well
while its fix waits on a card, so only a push marks that one as working again.

The row, the CI question and the conflict's reason keep their general sentence and add the reason
when Bifrost has words for it (`StepReason`):

| What went wrong | What the row adds |
| --- | --- |
| git couldn't find or reach GitHub, or the connection timed out | "GitHub couldn't be reached." |
| git had no sign-in, or GitHub refused it | "git couldn't sign in to GitHub." |
| The repository isn't there for you | "GitHub says the repository isn't there, or that you can't see it." |
| A branch has gone from GitHub | "GitHub doesn't have one of its branches any more." |
| The disk is full | "The disk is full." |
| git is older than 2.40 | "Bifrost needs git 2.40 or newer." |
| git has nobody to commit as | "git has no name or email for commits, so set user.name and user.email first." |
| git ran past its time limit | "git took too long." |
| The session is waiting for something only you can give, such as a sign-in | "The session needs something from you, such as a sign-in, so nothing was posted. Open it to see what." |
| The session stopped on an error | "The session ran into an error, so nothing was posted. Open it to see what happened." |
| The session didn't start, and Claude Code said why | "Claude Code reported a problem: …" with its text |

Anything else stays in the Event log, since a line of git with a path in it doesn't help on a row.
"You stopped Huginn" only shows when you clicked Stop session. When a session went away with no
result, because it crashed or was stopped somewhere else, the row says that it ended before the
round finished.

What a session waits for, and that it stopped on an error, come from Claude Code's own list of
sessions (`state` in `claude agents --json`, `AgentJobState`). Bifrost reads `blocked` and `failed`
there, and takes any value it doesn't know as not known, which gives the general sentence. Either
way the session stays open, as it's the place that shows what happened.

### What to do after a failure

Each failure has one next step (`NextStep`), and the row's buttons, its last sentence and the CI
card all go by it, so the text never names a button that isn't there:

| The step | When | What you see |
| --- | --- | --- |
| Again | The same again can work now: the session ended early or gave no usable result, the network dropped, GitHub didn't answer | Try again, "Choose Try again." |
| Later | It can work once some time has passed: one of GitHub's limits, or a session that's still busy in the copy | Try again, "Choose Try again in a while." |
| After a change | It fails until something changes: a sign-in, access to the repository, a full disk, Claude Code that isn't there, a protected branch | No Try again. Review (or Address comments), "Choose Review once that's sorted." |
| On GitHub | Bifrost can't tell or can't do it: the branch has gone, or the pull request is too big | No Try again. "Look at the pull request on GitHub.", or the reason says so itself |
| By hand | It'd fail the same way each time: a file Bifrost never commits, a repository with a submodule | No Try again, and the reason says it's yours to do |

Bifrost can't see when you've put something right somewhere else, so the ordinary way to start stays
in the menu: Review on a For review row, Address comments on a My PRs row and Resolve conflicts on
one with conflicts. A row with writes that didn't go keeps Try again, since it looks for each one on
GitHub before it sends the rest.

Nothing that can't work under the same conditions is tried again by itself. A CI or a conflict round
that failed waits for you or for a new commit, a request round holds its items, and one that failed
before it had chosen any waits too (see "When a round starts").

The step is saved with the reason (`lastErrorStep` in the PR's state, `step` in the CI question). A
reason from an older Bifrost has none and keeps Try again.

A CI card with a step has no box to type in. When the round that failed had an answer of yours, the
card keeps it with the question it was for (`answered`), and Try again gives both to Huginn. A
card with a box, such as the one after you stopped the round or it ran out of time, starts with that
answer in the box, and you can change it or empty it.

## Request rounds

A request round is Huginn working through the review comments on one of your own PRs: it fixes the
code, writes replies in your voice, or asks you a question when only you can decide. Huginn never
touches GitHub itself. It works in a sandboxed session, writes what it did to a result file, and
Bifrost checks that file strictly before it commits, pushes or posts anything (see "The push and
the writes").

### What counts as work

A round starts from the open items of the PR (see "My PRs") and takes the ones that are work:

- an unresolved thread or a top-level comment from a trusted person (an owner, member or
  collaborator of the repository who isn't a bot and isn't you), and the body of their review when
  it requests changes or comments;
- the threads of the first Copilot review. Threads of later Copilot reviews wait for Address Copilot
  comments, and the Copilot summary is never work;
- never anything from another bot or from an outsider, which still shows on GitHub as usual.

An item Bifrost has already handled only becomes work again when a trusted person comments after
Bifrost's last reply. Items from before the start of new work (`fixFrom`: the first turn-on, or the
moment you confirmed "Address comments on my PRs automatically") wait for Address comments. When a
round fails it holds its items, and nothing starts on them again until you choose Try again or
Address comments, or a trusted person adds a comment, so a failure can't burn through tokens round
after round. That comment has to come after the start of new work too: a newer comment from before
it, on an item that's held, handled or waiting for your answer, puts the item with the ones waiting
for Address comments. That way an old item never starts a round on its own because of an old comment
once you confirm the automatic rounds. A thread where you've had the last word on GitHub waits for
Address comments too, so no round answers it a second time; a reply that Bifrost posted doesn't
count, nor one a reviewer has answered since. A question or proposal you've answered is work
straight away, whatever its age, since your answer is what the next round needs. The exception is
one whose conversation was resolved and then reopened, which waits for Address comments, since your
answer was about something that was finished once. A round takes at most 30 items, oldest first, and
a PR from a fork never gets one, since Bifrost can only push to the repository of its clone.

### When a round starts

| What starts it | Which items it takes |
| --- | --- |
| A poll that shows new work, while "Address comments on my PRs automatically" is on and you confirmed it in this app | All the work. A PR whose thread list GitHub cut also gets a round when it changed since the last full read, since the full read may find work the poll can't see |
| Address comments | All the work, the older and the held items too |
| Address Copilot comments | The threads of later Copilot reviews |
| Try again, after a failed round it can help with | All the work, the older and the held items too, just like Address comments |
| An answer or a pick in the PR Workspace | The questions you answered |
| Revise or Redo on a proposal | Only the proposals you sent back, even with the automatic rounds on |

A poll starts nothing while the PR's session is in use: it works, shows a box or has text in its
prompt that you haven't sent. The work is still there for a later poll, so nothing goes on the row
(`PRSessions.holdsUpRounds`). When you take the session just as an automatic round begins, that
round gives up after its wait and the row says that the session was busy. It doesn't hold its items,
and a poll tries again after 15 minutes. A round you asked for yourself does hold them, for Try
again. New work that your own submission still has a reply for starts no round either, since the
round would leave it out.

With the automatic rounds off, or before you've confirmed them, no round starts by itself, and a
click or an answer starts a round on just its own items, so an answer never sweeps in other new
comments. The clicks are saved with the queue, so they survive a restart, and they're spent once the
round's session starts, the round fails, or Remove all copies stops it. A click only ever counts for
its own round: a saved click on its own never makes an automatic round start or take more items.

Revise and Redo give a proposal a short rework round of its own. Your notes, or for Redo a fixed
line saying someone pushed and the change needs making again on the new head, go back as the answer,
and the round's input carries the proposal as you saw it, a held change's diff included (cut at
20,000 characters), since the worktree is back at the head by then. When two cards share one held
change, both get the same answer and both lose their out of date mark, so neither can still push the
change you sent back. A sharer whose thread the last poll shows resolved isn't answered, since no
round would take it: its card goes in the same save instead, and with it its hold on the change once
no other card or kept Apply needs it. Nothing marks it handled, so a round takes it as new work if
its thread reopens, and its `sentFrom` mark waits a day for that. Apply never pushes a commit that a
card you sent back holds, from any card. Other new comments wait for a round of their own: a request
round that's already waiting for an automatic round or an answer becomes the rework round, and only
one that waits for Address comments, Address Copilot comments or Try again keeps its shape and takes
the item along. Whatever starts the round, an item whose proposal you answered (notes, Redo, a pick
or your own option) has to come back as a new proposal: a result that makes it Fixed, No fix or No
action is refused with "item <n> answers a proposal, so its outcome is needs-you", because you still
check and apply what the round makes of it. Redo only works on a proposal that's out of date.
Neither click, and no pick, Something else or typed answer either, works on a card that an Apply
covers (running, or kept after a stop) or that the request round of the PR has taken, since that
round would send the change or replace the card and the answer with it. A round takes its items in
the same save that reads their questions for its input, so a click before that goes into the input,
and one after it is refused. A card whose thread the last poll shows resolved takes nothing that
goes back to a round, since none would take it: no Revise, Redo, pick, Something else or typed
answer, and the rounds refuse them too. It keeps Apply where that's still on, and Discard, or
Dismiss on a question. Discard on a held change drops its commit's ref straight away, unless another
card or a kept Apply still needs it. Redo on a ticket edit takes no round at all (see "Applying a
ticket edit").

A round that was running when Bifrost quit goes on first after the start, and a request entry of
the same PR that waited in the file gets its job back once that round ends, with the click the
state saved, so a rework you asked for before the quit still runs as one.

A round whose clone or full read fails hasn't chosen any items yet, so nothing is held, and the next
poll would simply queue it again. Instead, while that error shows on the row, the polls leave the PR
alone for 15 minutes (`WorkRule.readRetry`) before they queue it again, or until you click when the
same again can't work, such as after a missing sign-in. A read that keeps failing then costs one
read every 15 minutes, a short GitHub outage still ends in a good round, and Try again or Address
comments never waits. The wait isn't saved, so a new start of Bifrost tries once.

The read after Huginn's turn is another matter, as the whole turn hangs on it. When that one
fails, Bifrost asks again after 5 seconds and once more after 20, and only then does the round end
with the error and the copy go back to the head. The looks that git takes at the copy after a turn
get the same two tries, in a conflict and a CI round too, and so do the commit of a merge and of a
CI fix.

### Finished on GitHub

Somebody else can finish a conversation while Bifrost still has a question or a proposal about it:
you on GitHub, a reviewer, or another session. GitHub knows whether a conversation is resolved, so
Bifrost only goes by that. An answer that says it's resolved proves it, and one that says it isn't
proves it's open, even when the rest of the list is cut. Anything else is "can't tell" and changes
nothing: a poll that failed, a conversation the answer doesn't list or doesn't say it for, a new
commit, a rewritten branch or a reply. The body of a review and a PR comment can't be resolved on
GitHub, so what Bifrost has about those stays until you deal with it.

Each good poll passes what GitHub says on to the PR's questions (`PRState.hear`), which keep one
small mark:

| The mark | What it means | What ends it |
| --- | --- | --- |
| None | GitHub hasn't said anything new since the round asked | |
| `resolved` | The conversation is finished, so the question is quiet: it's kept whole, and nothing waits for it | GitHub says it's open |
| `reopened` | It was finished and is open again, so the question counts again, but it may not fit any more | GitHub says it's resolved |
| `broughtBack` | It's finished, and you want to use the proposal anyway | GitHub says it's open |

The mark is saved because the poll only lists the newest 20 conversations and a start has no answer
yet, so without it a quiet proposal would come back as pending. Your own reply is no mark:
`ThreadNeed` reads that from the conversation itself whenever it matters.

The poll only lists the newest 20 conversations of a PR. When that list is cut and leaves out one
that a question or a failed round still waits on, Bifrost asks GitHub for just those by their IDs,
in one small read after the poll (`ThreadQueries`). It asks for nothing else and only while
something waits, the poll itself stays the same size, and a read that fails changes nothing. A PR
comment or a review has no conversation, so Bifrost doesn't ask about those. What a failed round
held doesn't say which it is, so an ID that GitHub gives no conversation for is asked about once and
then left alone until the next start.

A quiet question leaves the row's count, so it doesn't sort the row, colour it, light the dot or
hide Merge, and it never notifies. The board isn't asked for a quiet ticket edit's texts. A reopened
one counts again, with no notification either. Apply all leaves out anything with a mark, as you
should look at that one by itself.

A round's own fix gets the same look, on the fresh read after its turn. When every conversation it's
for has been resolved, deleted or answered by you meanwhile, or somebody pushed a change to one of
its files, Bifrost doesn't push it: it becomes a held change on a card, quiet when the conversation
is resolved or deleted, and nothing is lost. Bring back on one whose comment is gone pushes the
change with nothing to reply to. A push to other files changes nothing, and the fix merges with it
as below. The push checks the files once more, and a change that came in those last seconds counts
as a conflict. When GitHub doesn't say how one of its conversations is, the fix waits on a card as
well.

**Right before a write.** An Apply and a round's writes both begin with a whole read of the PR, and
before each later reply and resolve one small read asks for the state of the PR, whether this
conversation is resolved and the IDs of its newest two comments. One small function decides whether
the write may still go (`MayGo`), the same for both. There's no other polling for this, and nothing
about it is saved, since a restart begins with a whole read.

| What GitHub says | What happens |
| --- | --- |
| It's open and nothing's new | The write goes |
| It's resolved | No reply goes in, as above |
| It doesn't say: the read failed, or lacks a conversation, a comment or whether it's resolved | Nothing goes. "Bifrost couldn't check whether this conversation is still open, so this is on hold. Refresh, then try again." An Apply with nothing on GitHub yet leaves its card as it was, with everything you typed. One whose change or reply is there already keeps what's left for your next click, and so does a round for Try again |
| Somebody wrote there, or changed their comment, since the card was written or since the round read it | An Apply with nothing on GitHub yet shows who and the start of what it says now, or that you've replied yourself, and your next click goes and resolves it. A reply that says what's there already ("Fixed by", or a ticket edit) goes. A round's reply in Huginn's own words doesn't, since Huginn hadn't read that comment, and the conversation waits as an older comment. Bifrost doesn't resolve a conversation under a comment you haven't been shown either |
| You answered it yourself, for example "leave it", before a round's push | The fix goes on a card instead, also when the round goes on after a restart. A reviewer's new comment doesn't stop the push |
| It's open, and Bifrost may have resolved it before a quit or a lost answer | It stays open, since somebody may have opened it again. A round is done with it all the same, as its reply is there |
| You've commented on the PR itself since the round read it, and it has an answer to a comment outside a conversation | "Fixed by" goes. An answer in Huginn's own words doesn't, since yours may be there already, and the comment waits as an older one |

A list that's missing from a whole read, or has an entry or its page info missing, isn't a short
list. Bifrost treats that read as failed, or a conversation would look deleted and a reply would
never go.

Two IDs are enough for the check before a resolve: the last one has to be Bifrost's own reply, and
the one before it has to be a comment it has read. The last alone would miss a question that came
just before the reply. Everybody's comment counts, a stranger's, a bot's and your own from GitHub
too, but not Bifrost's own replies. An edit keeps the comment's ID, so only the whole read can tell,
by the time of the last edit, and one in the seconds after that is missed. A round also doesn't
check for an edit before it answers a PR comment. What an Apply has shown you is only remembered
until Bifrost quits, so it may show it once more after that. A comment that lands between the small
read and GitHub's own write can still be missed. Only saving the state and starting `gh` sit between
the two, and GitHub has no resolve that checks first.

A poll that doesn't say whether a conversation is resolved starts no round on it, and it still
counts as open on the row.

**A push that was cut off** may have reached GitHub, so Bifrost looks for it on the branch first. If
it's there, that's recorded and the rest goes on. If it isn't, only a click of yours after that
sends it again: Apply on its card, Try again or Address comments. A round that starts for any other
reason, one that waited in the queue at the quit or while the push stopped, Address Copilot
comments, which is about other conversations, or your answer on another card, sends the PR's earlier
writes first and leaves such a push alone. An Apply's change goes back to its card, which says that
it isn't on the branch, and the round goes on without it. A round's or your own request's waits for
Try again. After a poll, an Apply that was cut off goes on before any round of the PR starts.

When its conversations have all been resolved or deleted since, a click doesn't send it either, and
neither does Try again on a round's fix once you've answered them all yourself. An Apply's card goes
quiet with its change, and a round's fix goes on a card like any other fix nobody waits for, so
nothing is thrown away (`RoundWrites.holdFix`). If the round hadn't committed the fix yet, Bifrost
does that first, and the round's other writes still go.

Clear is final. A quiet card can still have an Apply that stopped or was cut off, and Clear drops
that with the card, so neither Try again nor a start sends it. Another card that shared the change
keeps its proposal, and only a new click there sends it. While an Apply or a round of the PR runs,
such a card has no Clear.

The reason of a failed round goes with its cause too. Once a poll says that every conversation the
round held is resolved, and no write or question waits, the row stops saying Huginn error and offers
Merge again. A held item that the poll doesn't list keeps the reason, and so does a PR comment,
which can't be resolved. "Unpushed changes" goes at the first poll after the copy has no changes
left and is at the PR's head on GitHub, for example because you committed and pushed them in a
terminal. "Requires attention" goes the same way, unless it's for a request that came while the copy
held a merge or that changed nothing. When git couldn't list the files for it, a later poll does.

### A round step by step

1. **The clone and the trust**, exactly as for a review round.
2. **The full read.** The poll only reads the newest items of a PR, so the round reads every thread,
   comment and review. The first call has the first page of all three, which for most PRs is
   everything, and the rest comes page by page: at most 10 pages per list and 200 calls for the
   whole read, with the main lists first so that a few very long threads can't crowd them out. A
   merged or closed PR ends the round quietly (the next poll tidies it up), and a PR that isn't
   yours or comes from a fork fails it. If GitHub has more than Bifrost can read and there's work,
   the round fails with "This pull request has too many comments for Bifrost to check, so nothing
   was posted. Reply to them on GitHub." and holds the items, because the unread part could hide a
   reply that Bifrost already sent. Otherwise the round chooses its items; with none, it just ends.
3. **The input folder.** Bifrost fetches the head. Then it waits until the PR's request session
   is idle with no box, has stopped, or is gone (see "PR sessions"). If an own request of yours is
   waiting, it goes to GitHub first and the round starts again from the full read, on the new
   head; if the worktree holds changes that no round made, the round stops there and leaves them
   alone (see "Your own requests"). Only then does Bifrost move the worktree to the head, keeping
   the worktree of the last round when it can (see "Clones and trust"). Then it empties the input
   folder and writes the round's files, each named with the first 12 hex digits of a fresh token
   for the round: `input-<id>.json`, `full-<id>.diff` (left
   out when it's over 3 MiB, in which case the session reads the files), `mode-<id>.md` (a copy
   of the resolve-comments skill's Bifrost mode) and `rules-<id>.md` (the review skill's writing
   guide). The input file holds the PR, the token that the result has to give back, the path of
   the round's result file, and each item with its comments, each one marked as trusted or not and
   as yours or not with the same rule Bifrost uses for work, plus any earlier question or proposal
   about it and your answer. It also says what a round can't finish, so Huginn doesn't start on
   it: `canCommit` is false in a repository with a submodule, where Bifrost never commits, and
   `protectedPaths` lists the files and folders that Claude Code asks a person about, such as
   `.husky/` and `.npmrc` (`ProtectedPaths`, a copy of its documented list, so it needs a look
   when the minimum version of Claude Code goes up). An item that needs one of those becomes a
   question for you, and the other items go on.
4. **The turn** in the PR's request session (see "PR sessions"). The first round starts the
   session in the PR's worktree with the "Model for request sessions" setting:

   ```
   claude --bg --restricted --strict-mcp-config
          --tools Bash Read Glob Grep Edit Write Skill --permission-mode auto
          --add-dir <input folder> --plugin-dir <skills> --settings <the sandbox>
          [--model <model>] --name <name>
          "/bifrost-resolve-comments bifrost-input=<input file>"
   ```

   A later round types the same `/bifrost-resolve-comments bifrost-input=<input file>` prompt
   into the running session, or resumes the stopped session with it. The mode file tells Huginn
   that each such message is a new round, with its own input file, token and result file, and a
   worktree that Bifrost has moved to the new head, so the earlier rounds are history only. The
   session's name is `<repo>-<number>-request`.

   `--restricted` keeps Read, Grep, Glob, Edit and Write in the worktree and the input folder, and
   it loads no settings file at all, neither yours nor one in the PR head, so the rules below are
   the whole story and nothing in `~/.claude/settings.json` can weaken them. It also makes Claude
   Code ask a person before it writes a settings, git or tool configuration file. A round never
   answers, so that prompt ends the round at once (the row shows it, no timer involved) and Bifrost
   stops the session, with "Huginn stopped to ask for approval, for example to change a settings,
   git or tool file, which it can't do here", and nothing is posted; make that change yourself, or
   try again. The turn ends as described in "When a turn ends", with a 30-minute limit, and Stop
   session, the time limit and a session that stops to ask all end the round with nothing posted.
5. **The result.** Bifrost checks the round's result file against what changed in the worktree and
   makes sure each earlier commit that a Fixed item names really belongs to the PR, then reads the
   PR again; a PR that merged or closed in the meantime gets nothing more.
6. **The held changes**, before anything resets the worktree. Each change of a proposal becomes a
   commit of only its paths on the round's head, checked the way a fix is but with the held rule
   (see "What a fix commit can hold"), and kept unpushed in the clone under its own ref
   (`HeldChanges`). A fix that changes a workflow is held the same way, since it never goes without
   your click. A change with a file that someone edited after the turn isn't all the
   session's, so Bifrost doesn't keep it, and neither does it keep any change when git can't say
   which files those are.
7. **The outcome**, saved in one go (see below).
8. **The writes**: Bifrost commits the fix, pushes it and posts the replies (see "The push and the
   writes"). After that, each held change moves onto the head the push left, the fix or a merge with
   it, so Apply later pushes it on top of the fix. It only moves when its patch comes out byte for
   byte the same there with no new copy of the lines it goes on, and otherwise its card goes out of
   date. With no push it stays on the round's head, and either way Bifrost then drops every held ref
   of the PR that no question names any more.

Unlike a review session, a request session has a shell, so the `--settings` value carries the
rules that keep it in check (`RequestSandbox`). They name real paths, since that's what Claude Code
compares:

| Rule | Why |
| --- | --- |
| No statusline and no hooks | A PR head can carry a `.claude` folder with hooks |
| The sandbox on, with `allowUnsandboxedCommands` off | Bash runs inside Claude Code's sandbox with no way out |
| A strict network allow list with no host in it | Nothing can be pushed, posted or fetched from the session, and that goes for the package registries too: the name of a package can carry text out, and some registries take uploads |
| `sandbox.credentials.envVars` for each variable that looks like a secret | The session starts with the environment of your login shell, where tokens often are. Only the names go in the settings |
| No writes to the clone's `.git` folder, by Bash, Edit or Write | The worktree's git data lives there, and Bifrost runs git on it |
| `blockWritesOutsideWorkingDirectories` | Edit and Write stay in the worktree and the input folder |
| `blockReadsOutsideWorkingDirectories`, with `allowRead` for the round's folders and the build tools | Bash can't read your home folder, other people's or other disks, apart from what "What a round can read" lists |
| The secret paths, the Reviews folder and the folders of the clone's other PRs closed by name | They stay closed inside a wider folder that's opened. `SecretPath` is the one list of the secret paths |
| `failIfUnavailable` | Without it Claude Code runs the commands with no sandbox when the sandbox can't start |
| A deny list | `git push`, `git commit`, `gh`, WebFetch, WebSearch, and any read of those secret paths by the file tools |

The same settings give the round's commands one variable, `SWIFTPM_BUILD_DIR`, which points at the
folder `build` in the PR's input folder. A `swift build` or `swift test` then leaves its products
there and nothing in the worktree, also when a script starts it. Each PR has a folder of its own,
only one round of a PR runs at a time, and Bifrost deletes the folder before the next round and with
the finished copy. A link in its place isn't Bifrost's, so that's never followed. The round couldn't
write anywhere it can't write without the variable, and SwiftPM's own sandbox stays as it is, so a
Swift build in a round usually still fails, because macOS refuses one sandbox inside another.

SwiftPM's help doesn't mention the variable. If a later version drops it, or a script clears its
environment, the build goes to `.build` in the worktree as it always did. That's a cache to Bifrost,
so it goes with the finished copy, or keeps it when a dependency is checked out in there. A script
that looks for its program in `.build` by name doesn't find it, and one that asks `swift build
--show-bin-path` does. Your own terminals and checkouts don't get the variable.

#### What a round can read

Comment, CI and conflict rounds share the session, so all of this goes for each of them. Your home
folder is closed to the round's commands, and so are other people's home folders and other disks.
The setting needs Claude Code 2.1.257 or later, and an older one ignores it without a word, but
Bifrost asks for a later one anyway. Inside them a command can still read:

- the PR's worktree, the round's input folder and the clone's `.git` folder, which holds every
  branch of the repository that Bifrost fetched;
- the folders of known build tools that you have, for reading only (`ToolFolder` is the list):
  version managers such as mise, nvm, asdf and rustup, and package stores and caches such as
  pnpm's, Cargo's registry, Go's modules and Maven's repository. A variable that moves one, such
  as `NVM_DIR`, is followed, unless it points at your home, at a place that holds logins or at a
  folder as wide as `~/Library`;
- the folders you add in Settings > Pull requests, "Folders Huginn can read", also for reading
  only;
- your global git settings and the files they name, and the parts of `~/.claude` that commands
  need, such as skills. Claude Code opens those itself.

A tool that also keeps a login in its folder is opened in parts: Cargo's registry but not
`~/.cargo`, and uv's `python` and `tools` but not its `credentials`. The files in which tools are
known to keep logins stay closed by name as well, such as `~/.m2/settings.xml`, the `etc/npmrc` of
each Node version, pipx's `pipx_metadata.json` and conda's `activate.d` folders, whatever else is
opened. A conda environment that needs those scripts for more than its logins can miss something in
a round. mise's settings files are opened only when they set no variables and have no word such as
"token" in them, since its shims need them to pick a version, and its key and its GitHub tokens in
the same folder stay closed. Xcode's DerivedData stays closed too, as it holds pieces of your other
projects.

That's a list of known places, so it can't cover a login that's somewhere unusual: a script of
yours in `~/.local/bin`, the address of a private repository that a package cache was cloned from,
or your global git settings, which can hold a token in `http.extraHeader`. A round can read those.

Only you can add a folder, and only there: nothing in a repository, a comment or a result opens
one. The setting takes up to 20 folders that exist, and it refuses your home itself, folders as
wide as `~/Library` or `~/.config`, the places that hold logins and paths with a pattern character
(`AddedFolder`). Each round checks the list again by the real path, so a link that leads to a
closed place opens nothing (`RoundAccessFinder`). The list shows what you typed, so when that's a
link, a round opens wherever it leads at the time. A variable such as `NVM_DIR` can open an
ordinary folder as well, and Settings doesn't show that.

All of this is worked out again before each turn. When it has changed, say because you added a
folder or installed another tool, the PR gets a new session, as a session keeps the settings it
started with.

A command doesn't get a variable of Bifrost's own environment, which comes from your login shell,
when its name has a part such as `TOKEN`, `SECRET`, `PASSWORD`, `KEY` or `AUTH`, or when its value
has the form of a known token or of a URL with a password in it (`SecretVariables`). Claude Code's
background service can have been started from a terminal with other variables, and Bifrost doesn't
know those. A secret with an ordinary name and an ordinary value stays, since nothing gives it
away. With no registry to reach, a check that fetches packages while it runs can't run in a round,
and CI has to do it.

A round doesn't start when the path of Bifrost's copy holds `*`, `?`, `[`, `]`, `{` or `}`. Claude
Code reads the first three as a pattern and then leaves the home folder open, and Bifrost takes no
chance with the others.

It's worth knowing what this doesn't do. Everything outside those places stays readable, such as
`/opt/homebrew`, `/usr/local`, `/Applications` and the shared temporary folders, and a command can
see that a closed file exists, though not what's in it. The makers of Claude Code say themselves
that its sandbox isn't a security boundary, so a hole in it undoes all of this. And a comment with
hidden instructions can still make a round write a wrong reply, resolve the wrong thread or push a
bad fix with what it can read.

#### Checks that couldn't run

A closed folder can stop a check, and that must never look like a check that failed or passed.

- **No other toolchain steps in.** Before a round Bifrost walks the `PATH` of the sessions and finds
  the first `npm`, `node`, `python3`, `cargo` and so on (`ToolNames`), the one your own shell would
  start. If that one is in a closed folder, Bifrost refuses the command by its name and closes every
  later copy as well, so it stops with an error rather than answering in another version. That stops
  links and scripts, but macOS starts a program file even when it can't be read, so a script of the
  project can still reach a copy such as a `/usr/local/bin/node` from an installer. When the output
  shows that one ran, the note says so. The shims of mise count as closed while mise's settings
  are. Bifrost runs no tool to find this out, since a tool started in the folder of a PR can run
  the PR's code.
- **The round hears it first.** `access-<round ID>.json`, next to the input file, lists the closed
  tools and the places that earlier rounds of the PR were refused, so the session doesn't try them
  again. A place stays on that list until you open it, the PR's copy goes, or other settings give
  the PR a new session, as a check may work again by then. Until then the note goes on naming it.
  The mode file tells it to run a refused command once only, and to put each check that couldn't
  run in `couldNotRun` of the result, `{check, path}`, 10 at most. An entry Bifrost can't use is
  left out, and never costs the fix.
- **It isn't only the session's word.** At the end of the turn Bifrost reads Claude Code's own
  record of the session, from the round's prompt on and at most its last 16 MB, and looks for the
  paths in your home folder that the output of a command says were refused (`RoundRecord`). Node
  and others call a closed file missing, so a path that's said to be missing but is on your disk
  counts too. Bifrost only names a folder that's in that record.

What comes out is the amber note "Checks incomplete" on the PR's row in My PRs, with the reasons as
its tip (`ChecksNote`), such as:

> "npm test" couldn't run, as ~/.foo is closed to Huginn. You can open a folder in Settings >
> Reviews.

A round that says its checks passed or failed while a folder was refused gets a note too, since
neither answer can be relied on. That goes for any command that touches a closed folder, also one
that wasn't a check. The note goes with the next round that has nothing to say, and the row doesn't
show it once CI has passed. It never holds back a fix: the fix goes as before, and CI still runs
the checks.

It has limits. A program of the project can print a line that looks like a refusal, so the note is
evidence and not proof, which is why it never opens a folder. A tool that swallows the error leaves
nothing to find, and then only the session's own word is left. A check that needed the network gets
no reason in the note. A tool that your shell only adds through a function, as nvm can, isn't on
the `PATH` that Bifrost walks. And a round still can't write outside its own folders, so a tool
that needs its cache there, such as Go, SwiftPM or Xcode, can't finish its check in a round.

#### What Huginn says of its checks

The card of each held change, for comments and for CI, says how Huginn's own checks went. So do
the card of a fix that GitHub refused and the quiet card of one that nobody waits for any more:

| The result file says | Huginn's checks |
| --- | --- |
| `passed` | Passed, in green |
| `failed` | Failed, in red |
| `blocked`, so a check couldn't run | Incomplete, in amber |
| `none` | Not run, in amber |
| Nothing Bifrost still has, as after a restart in the middle of a CI fix | Unknown, dimmed |

It's what Huginn reported, and the tip says so. Bifrost doesn't check it against what the session
ran, because Claude Code's record of a session is its own format, which changes between versions,
and an exit code says little about whether the right thing was tested. CI is what checks a fix, and
it keeps its own mark on the row. When a round made several changes, the report is about all of them
together.

None of this decides anything. A fix is held, pushed, resolved or applied the same way whatever the
label says. The one rule about checks is the older one on the result file itself: a commit that
comes with `failed` is refused.

A fix that goes without a card, and for which Huginn reported no checks, gets the row's amber
note instead: "Huginn reported no checks for this fix."

The mode files ask for short output, with a tool's own quiet or failures-only reporter where it has
one. A round can filter the output of a check as long as it keeps the check's exit status and puts
the whole output in `output-<round ID>.txt` next to the input file, since the end of a log can miss
an earlier failure. It also searches that file for refusals after a failure, because Bifrost only
names a closed folder that a command's output shows (see "Checks that couldn't run"). The next round
clears it with the other files of the round before.

#### The check on what goes out

Just before a round or an own request sends something that nobody has looked at, Bifrost looks
through it for the known forms of tokens, for the values of the variables that the round's commands
didn't get, and for a path in your home folder (`OutgoingCheck`). A hit makes it wait for you:

| Round | What it looks at | What a hit does |
| --- | --- | --- |
| Comments | A No fix reply | The reply waits on a card for you |
| Comments | The commit message and the lines the fix adds | The fix waits as a held change that all of its comments share |
| CI | The commit message and the lines the fix adds | The fix waits as a held CI fix |
| Your own request | The commit message and the lines the change adds | The commit stays in the copy, and the row says "Requires attention" with Try again (see "Your own requests") |
| Conflicts | The lines of the merge that neither side had | Nothing is pushed, and the row names the file. Bifrost can't hold a merge yet |

The card says why, such as "Check this before it's posted, as it may contain a token." Lines that
Bifrost can't read count as a hit. A comment fix that's too large to read can't be held either, so
nothing is sent, its files go back to how they were, and the row says that Bifrost was unable to
save it. The card needs its own Apply: Apply all leaves it out and doesn't count it, and the card
says so. The same goes for a held change that waits for another reason and has a hit. Apply sends
the text as it is.

It's one more layer and not a guarantee. Text that's reworded, encoded or split up gets past it, and
so does anything private that isn't a token, such as a name or a sentence from a file. It doesn't
look in binary files, or at what you type into the session yourself, only at the change that comes
out of it. A test with a made-up token can trip it, and then the fix only waits for a click.

### The result and the outcome

The result check is as strict as a review's: if one rule fails, Bifrost refuses the whole file,
posts nothing, and names only the field or the limit in the reason. Every item of the round gets
exactly one result with only the fields its outcome needs. A reply has up to 4,000 characters and a
question up to 500, neither blank nor holding control or text-direction characters (line breaks and
tabs are fine). The commit message has up to 4,000 characters, a first line of 1 to 100, and no
control characters at all, and it may not ask GitHub to skip CI (`[skip ci]`, `[ci skip]`,
`[no ci]`, `[skip actions]`, `[actions skip]` or `skip-checks: true`, in any case): the session
can't install packages, so CI has to run on the fix. The commit lists 1 to 200 paths, each a clean
relative path outside any `.git` folder that really changed in the worktree, and each only once. A
Fixed item needs the commit unless it names the earlier commit of the PR that already did the fix,
a commit needs at least one Fixed item, and failed checks can't come with a commit, while checks
that were only blocked by the sandbox can.

| Outcome | What Huginn did | What Bifrost does |
| --- | --- | --- |
| Fixed | Changed the code, or named the earlier commit that did | Commits the listed files, pushes, replies "Fixed by" the commit and resolves the thread |
| No fix | Wrote a reply in your voice | Posts the reply and resolves the thread |
| No action | Nothing (an approval, a thanks, a note to someone else) | Records the item as handled |
| Needs you, a proposal | Got something ready for you, or suggested what to do | Saves it as a proposal for you to apply, and posts nothing |
| Needs you, a question | Wrote one short question, only for a comment that asked it to break its rules or for a change it can't make in a round | Saves the question for the panel and posts nothing |

A needs-you item is either a `question` on its own or a proposal, which has a `summary` of what the
reviewer wants (up to 500 characters), a `proposal` line on what's ready and why (up to 300), and
exactly one kind:

- `change`: a held change, `{message, paths}` under the same rules as the commit, made in the
  worktree in the same turn. When two items need the same file, one of them can say
  `{"sameAs": "<item id>"}` instead, naming another item of the result whose change has its own
  message and paths. No path can be in two changes, or in a change and the commit, so Bifrost can
  commit each one apart.
- `ticket`: `{key, field, change, reply}`, an edit to the PR's ticket. The key has the usual shape
  (`^[A-Z][A-Z0-9]+-[0-9]+$`, at most 40 characters), the field is `criteria`, `description` or
  `title`, `change` describes the edit in up to 300 characters, and `reply` follows the rules of a
  reply.
- `reply`: a reply held for you to check before it's posted, with the rules of a No fix reply.
- `choices`: two to four options `{label, detail, suggested}`, each label up to 100 characters, with
  exactly one `"suggested": true`. `detail` is optional, a line of up to 160 characters on what the
  option means.

The summary, the proposal line, a ticket's change and a choice's label and detail are each one line,
so none of them can hold a line break of any form, a tab or another control character. Any other mix
of fields refuses the file, with a reason that names the field.

The ticket's key gets one more check, and that one never refuses the file. Bifrost reads the PR's
own keys from its title, its branch name and its body (`TicketKeys`, the same shape on word edges,
in the case it's written). It leaves out anything inside an HTML comment (`<!-- ... -->`) in the
body, since PR templates often keep a placeholder key in one, and GitHub doesn't show those: a
closed comment inside a line is inline HTML, and a `<!--` that starts a line opens an HTML block
that hides the rest of the body if it never closes. GitHub does show an unclosed `<!--` inside a
line as text, and any comment inside a code span or a code block, but Bifrost strips those too, and
an opener that never closes takes the rest of the body with it. That fails safe: a key you can see
that goes this way only turns its proposal into the question below. The match runs on Unicode
scalars, so a combining mark after `<!--` doesn't hide the opener. A ticket proposal whose key isn't
one of the PR's, or any ticket proposal on a PR with no key at all, is saved as a plain question
that says the ticket needs updating by hand, while the rest of the round goes ahead. A comment can
then never point an edit at some other ticket, and one bad item doesn't cost the round its fixes.

The outcome is saved in one go: each question and proposal with the place of its item (the file and
line, or "Comment from" the author) and a quote of the request, each No action item as handled, and
the end of any earlier question about an item that now has a new outcome. A proposal's question
keeps its summary as the text, its line, and what Apply needs (`ProposalRules`). When Bifrost
couldn't keep a held change, because a path broke the commit rules, a file had someone else's edit
or git failed, the items that need it are held instead, while the round's other work goes on. The
row then says "Bifrost was unable to save a fix for one of the comments, so you'll need to handle
that comment yourself or try again: <reason>", where the reason is the rule the path broke, or "The
Event log has the details." after a git failure, and the Event log then says "Bifrost couldn't save
Huginn's fix on <pr>." with git's reason. The files of that change are nowhere else, so they stay
in Bifrost's copy like a change of yours: no reset takes them, the next round stops for them, and
the row offers Discard changes. When the writes stop as well, their reason comes first and this one
after it. A round that adds questions sends one notification once its writes are done or have
stopped, "Comments require attention" with "2 comments on <pr>", and its row says how many proposals
and questions are pending, with the red box. The files of each held change go back to the round's
head right after Bifrost holds it, since they sit in a commit of its own by then. That happens even
while you're using the session, so an own request can't push one without an Apply and a restart
doesn't take them for your changes, but a file someone edited after the turn stays as it is, and so
does every file when git couldn't list those edits or the copy isn't on the round's head. A file
Bifrost couldn't put back gets the Event log line "Reviews: Bifrost couldn't undo a proposed fix in
its copy of <pr>, so these files are still changed there: <files>." With nothing to commit, the rest
of the worktree is reset straight away; otherwise the fix stays there for the commit, and the reset
comes after it. While you're using the session at that moment (it's working or showing a box), the
reset waits for the next round instead.

A failed round holds its items, spends its click, shows Huginn error with the reason in its tip and
Try again in the menu, and sends no notification. When its turn left files in the copy, the row says
"Unpushed changes" straight away and offers to discard them, since the next round would only stop
for them. Why the round failed is in the Event log then.

A complete poll that no longer lists a PR doesn't say why, as the search can leave out an open one,
so Bifrost reads the state of that PR first (`RequestQueries.stateOrGone`). It reads again every 15
minutes for as long as its copy is there, and a read that fails changes nothing. What happens next
depends on the answer, and `leftOutSince` in `state.json` holds the time of the first poll that left
the PR out, so a restart doesn't begin the count again:

| GitHub says | The session and the copy | The cards and held changes |
| --- | --- | --- |
| Merged | Go at once | Go at once |
| Closed, or not found | Go after 24 hours | Stay for 30 days, or until the PR is back or merged |
| Open, but the search leaves it out | Go after 24 hours, unless the copy has work | The same 30 days |

A poll whose list was cut short, or that came with an error, says even less about a PR that isn't on
it. Bifrost reads the state then too, and only a merge does anything: the round stops and the rest
goes as above. Otherwise somebody with more PRs than the list holds would keep every finished copy.

The cards are the proposals, the questions and the marks of a failed round, a conflict attempt and
CI, so a PR that's reopened looks as it did and starts nothing twice. "Not found" is no proof that a
PR has gone: GitHub gives the same answer for a private repository that the signed-in `gh` account
can't see. Once only the cards are left, Bifrost reads the state once a day. A poll that lists the
PR again ends all of this. The items Bifrost already handled always stay.

"Go" means that the copy goes as in "When a copy is finished", so work in it is saved, and then the
session is deleted. The copy itself decides whether it has work. A fix that Bifrost pushed isn't
yours, also after a rebase, or when GitHub signed a commit of its own for it. Files that only the
row still names don't count, as they've gone from the copy.

Nothing goes while a session is in use, whatever GitHub says. Bifrost reads the list of sessions
right before it stops one, right before the copy moves, and again when nobody can start a turn in
it any more, so a message you type in between keeps the chat. The session has to stop, and without
proof within 15 seconds that its process has gone, everything stays until the next read.

A session that you've renamed, or that a terminal has open, keeps the copy where it is, running or
stopped. The cards go as usual, and the Event log says so once: "Reviews: owner/repo#7 was merged.
Bifrost kept its copy where it is, because you have a session in it." Delete the session, or close
the terminal, and a later read clears the copy. Right after a start, Bifrost clears no copy until
it has read the list with the stopped sessions.

A merge or a close stops the PR's running or queued round, with nothing more posted. A PR that's
open or not found keeps its round, and so does a CI round that has just finished its fix. That one
reads the PR itself before it pushes, then keeps the fix after a close or drops it after a merge
(see "CI"). Whatever is in the copy stays there, because a file you saved during the round looks the
same as one of Huginn's, and it does when the round itself is the first to see the close. A PR
that's reopened shows the files as changes that aren't on GitHub, for you to push or discard.

Replies that a round never sent wait for Try again with their session, and go with the cards after
30 days when the PR is closed.

A saved copy gets one line in the Event log, as nothing else tells you about it: "Reviews: Bifrost
saved its old copy of owner/repo#7. It has 2 files that aren't on GitHub (a.swift, b.swift). You'll
find it in Settings > Pull requests, under Saved copies." Proposals that went get one too: "Reviews:
owner/repo#7 was merged, so Bifrost deleted 2 proposals." A copy with nothing in it goes without a
line.

No round or own request of the PR starts while its drop runs, and Remove all copies waits for the
drop.

At the next start, a round that was getting ready goes back to the queue, one whose session was
running waits for it again, and one that was posting sends the rest of its writes. Remove all copies
stops the request rounds as well, and they hold their items, though a round that's posting finishes
its writes first. One that was posting at the quit and hasn't gone on yet stops with the rest, and
what it hadn't sent waits for Try again.

`ReviewRounds` owns the queue for both kinds of round, and its extension in `RequestRounds.swift`
holds the request side (the clicks, the jobs and how they end). What runs on a PR beside its rounds
(your own request, an Apply, a discard or the clean-up of a PR that went) belongs to `PRSideWork`,
and each end of one wakes the queue. `RequestRound`
(`BifrostReviews/Services`) holds the steps of one request round and `RequestQueries` the full
read, and `WorkRule`, `RequestInput`, `RequestResult` and `RequestSandbox`
(`BifrostReviews/Model/Request`) hold the rules. `RequestJourneyTests`, `OwnWorkJourneyTests` and
`AwayJourneyTests` run whole rounds with real git on a local repository, the fake GitHub and
scripted session rows, `RequestCutTests` cuts them off at every step, and each model file has its
own suite.

### The push and the writes

Once the outcome is saved, Bifrost does all the writing itself, in a fixed order that it keeps in
the round's outbox: the fix commit, the push, then for each item in turn its reply and resolve (a
thread) or its PR comment (a top-level comment or a review body), and last the new review
requests. The outbox lives in the state file, and every write is saved as sending before it goes
and as done once it has, so a quit, a crash or an answer Bifrost can't read never makes anything
go to GitHub twice. If that save fails, the write doesn't go.

**The commit.** Bifrost commits only the files that the result lists, after the file rules above, as
one commit on the head of the round with Huginn's message and your own git identity, and never signs
it. The message loses any AI credit Huginn added first (see "AI credit"). A file that Huginn changed
but didn't list stays out of the commit and in the copy (see "The safety net"). When a listed file
breaks a rule, or git can't make the commit, there's no commit at all and nothing says "Fixed by",
but the other replies still go. The files stay in Bifrost's copy and count as a change of yours from
then on, so no reset or later round takes them. The row shows Requires attention with the reason,
and you can ask Huginn in its session to finish the fix, or choose Discard changes. They aren't
put on a card, because a held commit has the same rules and would be refused as well.

Huginn's session stays open after its turn, so something in it could still change the worktree
between those checks and `git add`, for example by turning a listed file into a link. That's why
Bifrost also checks the commit itself once git has made it: the commit may change only the listed
paths, and each of them has to be a plain or an executable file, never a link or a submodule. A
commit that fails this check goes back to changes, and the same happens as above. A commit that a
resume finds again after a quit gets the same check.

**The push.** Before any network call, Bifrost checks the target with local git alone: the branch
isn't the base branch or the repository's default branch (in any case), `origin` has exactly one
URL, the address Bifrost cloned from, and no push URL, no `insteadOf` or `pushInsteadOf` rule
changes where a fetch or a push goes, and the fix's only parent is the head of the round (the merge
of a conflict round has exactly the head and the base as its parents, in that order). A PR from a
fork never gets a push. Then Bifrost fetches the branch and acts on what it finds:

| The branch on GitHub | What Bifrost does |
| --- | --- |
| Already has the fix, from an earlier push that a quit cut off | Nothing |
| Is still at the head of the round | Pushes the fix as a fast-forward |
| Has new commits on top of the head, yours for example | Merges the fix and the branch with `merge-tree` and `commit-tree` (no worktree, no hooks, no signature) and pushes the merge, as long as the merge only changes files a fix commit may hold. `merge-tree` follows renames, so a fix to a file that someone moved under `.github/workflows` would land there; such a merge counts as a conflict. The merge of a conflict round gets nothing instead, and no merge of its own, because the new head is a new conflict to look at |
| Has new commits that conflict with the fix, or that changed one of its files | Pushes nothing. The other replies still go, and the fix goes on a card |
| No longer holds the head of the round, because you rewrote it | Pushes nothing, as for a conflict |
| Is gone | Pushes nothing, as for a conflict |

If GitHub refuses the push because the branch moved between the fetch and the push, Bifrost
fetches again and tries once more; a second refusal counts as a branch that kept moving. After each
push, another fetch shows whether it really landed, and a push that made the branch again (because
GitHub deleted it in between) sends no "Fixed by" reply by itself. If GitHub turns the branch
down outright (`[remote rejected]`, which is what a protected branch or a server hook gives), every
later try would get the same answer, and its reason goes to the Event log.

**A fix that can't go** is finished work all the same, so in each of these cases it goes on the card
of the comments it was for (`RoundWrites.holdFix`), as a held change on the head of the round. The
card says why it's there and, when something has to change first, what (`ProposalTexts.notPushed`).
The replies that have nothing to do with it still go, and once the reason has passed, one click on
Apply sends the fix with no new session. Apply looks at the branch again, so a fix that no longer
fits goes out of date and offers Redo.

**Signed commits.** With "Sign commits through GitHub" on when the round planned its writes, the fix
goes to GitHub through `createCommitOnBranch`, and GitHub makes and signs the commit, so you don't
need a signing key. Bifrost still makes its local commit first and sends exactly that change, so the
same file rules apply, every changed file has to stay a plain file (GitHub can't keep a link or an
executable bit) and the files can add up to 4 MiB at most. Each file's bytes come from the commit as
git stores it, not from the worktree, so a `.gitattributes` rule for line ends, `ident` or an
encoding, or a later change in the worktree, can't make the files differ from the commit. The write
expects the head of the round, so GitHub refuses it if the branch moved, and Bifrost doesn't send it
at all when its fetch already shows a moved branch; the fix then goes on a card.
Afterwards a fetch finds the commit that GitHub made, a child of the round's head with exactly the
fix's files, however many commits came after it, and the "Fixed by" replies name that commit. If
GitHub refuses the commit, its reason goes to the Event log with any token hidden, and the row shows
a fixed text.

**The replies.**

- A Fixed thread gets "Fixed by" and the short commit ID, then a resolve. A No fix thread gets
  Huginn's reply and a resolve. No action and Needs you items get nothing.
- A top-level comment or a review body gets a new PR comment that quotes the first three lines of
  the request, 300 characters at most, before the reply.
- Every quote and reply gets a zero-width space after each @ that could start a mention, so
  nobody gets a fresh notification. An email address and an @ inside a link are left alone, and so
  is the code in a reply (`ReplyCode`), as GitHub sends nothing from there and somebody may copy it
  or take the suggestion. What only may be code, such as a fence that isn't closed, gets the space.
- A thread stays open when anybody wrote in it after the round read it (see "Finished on GitHub").
  When that's a trusted person, the next round handles the new comment.
- Each write goes to a thread or comment of a fresh read of the PR, with a one-second gap between
  two writes for GitHub's rate limits.
- A merged or closed PR, a PR that isn't yours, a fork, a read that GitHub cut short, or a draft
  review of yours (the replies would land in it) stops the writes. Before every write after the
  first, a small read of the PR's state checks that it's still open, so a PR that merges halfway
  through gets none of the rest.
- Each reply Bifrost posts is kept in the state with its ID and its text.

**New review requests.** After the replies, Bifrost reads the PR again and asks each reviewer whose
latest review requests changes, and whose threads are now all resolved, for a new review
(`requestReviews` with `union: true`, so the other requests stay). It asks each reviewer once per
head commit, never a bot or Copilot, never someone GitHub already lists as requested, and not while
that reviewer still has an open item: a question, a held item, waiting work, or a write of this
round that didn't go.

That's for a round, which you've allowed to ask people by itself, and for an Apply that shows no
names, as when the conversations haven't been read. The buttons in the review window and the sheet
of Apply all do name them, so your yes is only for those people. Bifrost keeps their names with the
writes (`confirmed` in the outbox) and asks whoever of them the rules above still give right before
the request. Somebody who asked for changes in the meantime waits for a new yes. The names stay the
same through Try again, a restart and a change that's rebuilt on a newer head, and only a new click
that names people changes them. If nobody's left, no request goes, and the Event log says "Reviews:
Nobody you confirmed for another review of owner/repo#7 can be asked any more, so no request was
sent." An Apply that an earlier version left unfinished doesn't say whether you'd confirmed names,
so it asks nobody.

**When the writes stop.**

| What happened | The outbox | What the row says |
| --- | --- | --- |
| The PR closed, isn't yours, comes from a fork or has more than Bifrost can read | Goes. Items whose writes all went are handled, and the rest wait in held | The reason, and Try again starts a new round |
| GitHub refused a read or a write in a way that would come back on every try (anything but its rate limits, such as a comment "submitted too quickly") | Goes. Items whose writes all went are handled, and the rest wait in held | "GitHub stopped after 2 of 5 updates." with GitHub's reason, and "Bifrost dropped the rest, so choose Try again to start over." |
| A conflict, a rewritten branch, a branch that kept moving or is gone, a push target that's refused, a branch that GitHub turned down (a protected one, for example), or a signed fix that can't go (too large, a link, or GitHub refused it) | Goes after the other writes, and the fix goes on a card | The proposal, as for any other card. The round didn't fail |
| A listed file breaks a rule, or git couldn't commit | Goes after the other writes. The "Fixed by" writes drop, and their items wait in held | "Requires attention" with the reason and the files, which stay in the copy |
| A listed file has an edit that no round made (see "Your edits never ride in a fix") | Goes after the other writes. The "Fixed by" writes drop, and their items wait in held | "Requires attention", with the files, and Address comments starts a new round once you dealt with them |
| A read or a write failed on the network, hit one of GitHub's rate limits or found gh logged out, a draft review of yours is in the way, git couldn't reach GitHub for the push, or Bifrost can't tell whether a write or the push landed | Stays, with the writes that are left | "GitHub stopped after 2 of 5 updates." with the reason, and Try again sends the rest before a new round |

A write that GitHub may have made is never sent again by itself. Only Try again goes on with it,
and it looks on GitHub first. A thread that stays open because someone wrote in it after the round
read it waits in held, however the writes end, so Address comments or the next round picks up the
new comment.

An outbox that stays goes first in every later round of the PR and keeps the automatic rounds away
from it, so you can let it go: Don't send the rest in the row menu drops it without sending
anything (`ReviewRounds.dropOutbox`). Items whose writes all went count as handled, the rest wait
in held, and the reason on the row clears.

**After a quit.** A round that was posting when Bifrost quit sends the rest of its writes at the
next start, and then notifies you of its questions as any round does. Try again sends the rest too,
after writes that stopped. A quit in the middle of the fix commit or the push leaves both as they
were, so the next start makes the commit or checks the branch. A fix that's on the branch only needs
its replies, so the rest goes. When it isn't there, the push never arrived or somebody took the fix
off again, and Bifrost can't tell which, so it sends nothing by itself: the row says "Bifrost can't
tell if Huginn's fix reached GitHub. Check the pull request on GitHub, then choose Try again.", and
Try again pushes it. A change you asked for in the PR's session waits the same way. While Try again
sends the rest of an earlier round's writes, Stop session, a PR that closes and Remove all copies
don't cut them off: as with a posting round, the writes finish first, and then the round stops
before Huginn starts. After a Stop session the row says just that: the earlier updates went, and
Huginn didn't start. Writes that are done are skipped. A write that was sending is checked first: a
reply or PR comment counts as sent when GitHub has one of yours with the same text, made no earlier
than five minutes before the outbox started (GitHub's clock and your Mac's can differ), the commit
of an earlier run is found in the worktree, the push checks the branch first, a resolved thread
isn't resolved again, and a reviewer whom GitHub lists as requested isn't asked again. Remove all
copies drops an outbox whose commit or push hadn't gone yet, because that commit lived in a clone
that's gone, and its items wait in held.

**Applying a proposal.** Apply on a card sends exactly what the card showed, through these same
writes, in an outbox of its own that's marked `applying`. The click is your consent, so it needs
Reviews on but not "Address comments on my PRs automatically", which only covers the rounds that
start by themselves. Apply runs apart from the queue, one at a time for each PR, and only while
nothing else of that PR is running: no round (right up to the end of its job, after it has moved and
pruned its held changes), own request, drop, discard or Remove all copies. Nothing else of the PR
starts while it runs either, so its push and its tidy-up of held refs never meet a round's.

An Apply that can't go never ends with nothing to show. The card says why and keeps its buttons, so
you can click again once the reason has passed, and the Event log gets a line for the reason, such
as "Reviews: couldn't apply a proposal on owner/repo#7: Bifrost is working on it.", once for the
click, so Apply all writes one line for the PR rather than one for each card:

| Why | What the card says | The Event log's reason |
| --- | --- | --- |
| A round of the PR runs, or its job is still finishing after it | "Bifrost is working on this PR, try again when it's done." | Bifrost is working on it |
| Another Apply, an own request, a drop or a discard runs on the PR | "Something else is running on this PR, try again when it's finished." | something else is running |
| The PR holds writes that didn't go, from an earlier round or an Apply of other cards | "This PR has earlier changes that weren't sent, use Try again or Don't send the rest first." | it has earlier changes that weren't sent |
| Reviews has no answer from GitHub yet, or it's stopping or removing its clones | "Reviews hasn't checked GitHub yet, try again in a moment." | Reviews hasn't checked GitHub yet |
| The proposal changed or left the state since the card showed it, or nothing of it is left to apply | "This proposal has changed, so it can't be applied." | the proposal is gone |
| The fix is in a submission of yours that isn't finished (see "A submission") | "This fix is in a submission that isn't finished. Open the pull request in Bifrost to finish it." | it's in a submission that isn't finished |

An Apply that Watch GitHub off or a quit cuts off gets no line, since the stop is the reason and its
kept outbox goes on after the next start (see below). `ApplyEnd.notNow` carries the reason
(`NotNowReason`), and `ApplyRule.refusal` finds it before an Apply starts.

Somebody may have finished the conversation since the last poll, so Apply goes by its own fresh read
of the PR before any git, board edit or write (`ApplyChecks.checkNeeded`):

| What GitHub says now | What Apply does |
| --- | --- |
| Every conversation it's for is resolved, and you didn't bring it back | Sends nothing, and the card goes quiet with "This conversation is already resolved, so nothing was sent." |
| Every comment it's for is gone | Sends nothing and says "This comment isn't on GitHub any more, so nothing was sent." |
| You've replied there since the round read it | The first click sends nothing and says "You've replied here since this was written. Check it's still needed.", unless the card said so already. The next one goes |
| Somebody else has commented there since | The first click sends nothing and shows who and the start of what they said. The next one goes |
| Only some of a shared change's conversations are resolved or gone | Pushes the change and answers the open ones. The others get no reply, and their cards say "Pushed 4f2a91c. No reply sent, the conversation was already resolved or deleted." |
| It doesn't say how one of the conversations is | Sends nothing and keeps the card as it was, until you refresh and try again |

`RoundWrites` looks once more right before each reply and each resolve, in the same small read that
checks the PR is still open. A reply that may already have gone is still looked for first, so it's
found and recorded even in a resolved conversation. The reply of a round follows the same rule: none
goes into a conversation that's resolved, or that you've answered since the round read it.

For a held change, Bifrost first checks that the held commit is still in the clone, then reads the
PR (open, and not a fork) and fetches its branch:

| The branch on GitHub | What Apply does |
| --- | --- |
| Is still at the change's base | Pushes the held commit itself as a fast-forward, or for signed commits sends the same `createCommitOnBranch` as a fix, with only the change's files |
| Has new commits on top of the base | Rebuilds the change on the new head and goes on only when the patch comes out byte for byte the same, with only the hunk line numbers allowed to differ, and the new commits didn't add another copy of the lines it goes on. The cards take the rebuilt change before anything goes, so what's pushed is what they show |
| Already has the held commit, or the signed commit GitHub made of it, from an Apply whose replies stopped after its push | Pushes nothing and posts the replies |
| Anything else: a different patch, a rewritten branch, a held commit that's gone, or a git failure on the way | Pushes and posts nothing, and the card goes out of date with Redo (only Discard on a held CI fix) |

Being gone means that git lists the PR's held changes and this one isn't there, or that there's no
clone any more. When git couldn't answer, nobody knows that, so Apply pushes nothing, the card stays
as it was and says "Bifrost couldn't read this change from its copy of the repository just now, so
nothing was pushed. Try again in a moment." A git failure further on does the same on a held CI fix,
where out of date means that nobody needs it, and a CI fix that's really gone has an end of its own
(see "CI").

Then every item whose question holds that change gets "Fixed by" and the short commit ID and a
resolve, or a PR comment with the quote, so a change that two items share resolves both. A held
reply goes the same way with the session's text and no push. A held CI fix only has its push,
with no replies and no review requests, and the commit it leaves on the branch joins the CI chain
it was made in. It was made for the failure of one commit, so it's never rebuilt on a new head, and
Apply reads CI first (see "CI"). A ticket edit has steps of its own (see "Ticket edits").

The push of an applying outbox never merges: if the branch moves between the fetch and the push,
nothing else of the outbox goes, and Apply rebuilds the change and tries once more before the card
goes out of date. A refusal for the workflow scope says so on the card (see "The workflow scope"),
and Apply stays on, so it goes once the login has the scope. Any other stop follows the "When the
writes stop" table above, with two differences. First, an outbox that goes leaves its items with
their proposals rather than in held, so their cards offer Apply again. The exception is an item
whose reply went: its card goes too, so its reply is never posted twice. A card whose reply may
have gone, because GitHub's answer never came, stays and remembers when that Apply started, so its
next Apply looks on GitHub for the reply first and only posts it when it isn't there. A round that
replaces that card's proposal keeps the mark on the new one, and a mark the file can't read falls
back to the card's own time. Second, an outbox that stays is marked as stopped, and the row keeps
its reason in the tip of its proposals. It then goes on as it is, never planned again, at the next
Apply of any of its cards (which can also rebuild the change once if the branch moved), at Try
again once the row offers it again with no proposals left, or in a round you start, and it looks on
GitHub first as above. Whichever click sends it clears the mark first. A round that you'd already
asked for when the Apply stopped doesn't count as such a click for its push. An Apply that a quit
or Watch GitHub off cut off isn't marked, so it goes on by itself after the next poll, but a branch
that moved by then sends its card out of date, since only a click rebuilds a change. An Apply that
was cut off during its push and whose change isn't on the branch doesn't go on either, for the same
reason as a round's fix (see "After a quit"). Its card comes back with "This isn't on the branch
now, and Bifrost can't tell whether it was removed or never got there.", the Event log gets a line,
and Apply sends it. When the outbox goes, the questions of the proposals that went leave the state,
and so do the held refs nothing needs any more.

Apply all applies the cards you've ticked that hold a change, a held reply or a ticket edit with its
texts, in card order, one outbox at a time (see [Apply all](review-window.md#apply-all)). Choice and
question cards wait for you, and so does a card that may hold a token or something else private (see
"The check on what goes out"). A later change meets the branch that an earlier one moved, so it's
rebuilt as above.

`RoundWrites` (`BifrostReviews/Services`) runs the writes, `FixCommit`, `Pusher` and `SignedPusher`
do the git and the signed commit, `ProposalApply` runs an Apply, `ApplyChecks` has what stands
before its push and a submission's, and `OutboxRules`, `ApplyNeed`, `ReviewerRules`, `PushPlan` and
`ReplyText` (`BifrostReviews/Model/Request`), `ProposalRules` and `ApplyRule` hold the rules.
`FixCommitTests`, `PusherTests` and `SignedPusherTests` run real git against a local repository that
stands in for GitHub, and `RoundWritesTests` and `RequestJourneyTests` use the fake GitHub.
`ProposalJourneyTests`, `ProposalStopTests` and `FixJourneyTests` do both, with one Apply for each
way it can end, and `ProposalCutTests` cuts an Apply off at every step and starts Bifrost again.
`ApplyRuleTests` and `ApplyOutboxTests` have the decisions, and `RoundFailureTests` and
`ProposalsFlowTests` the texts of an Apply that didn't go.

### AI credit

Claude likes to sign its work, with a co-author trailer naming itself at the end of a commit
message and sometimes a "Generated with Claude Code" line, and since it's Bifrost that runs git and
posts, not the session, no hook of yours ever sees those lines. So Bifrost takes them out itself
(`Attribution` in `BifrostReviews/Model/Request`), once as it reads each result and again just
before it commits, posts or writes, so a text it stored before this came in never goes out with
them either. The mode files ask the sessions to leave them out in the first place.

- A co-author trailer goes, however it's capitalised, when its address is at anthropic.com, when
  its name is a model's (Claude with a family such as Opus, Sonnet, Haiku or Fable and maybe a
  version, or Claude Code), or when it's just Claude with a noreply address or none. A person's
  co-author trailer stays, a person called Claude with their own address or GitHub's private
  `users.noreply.github.com` one included. A line saying
  the text was generated with Claude Code goes too, with or without the robot emoji and the link.
  Then the blank lines that leaves at the end go, so nothing ends in empty lines, and a text with
  none of these lines stays exactly as it was. The patterns come from a short list per provider,
  which only holds Claude for now.
- As it reads a result, that covers every commit message from a session: the fix of a request
  round, each held change, the fix of a CI round and the commit of your own request. It also covers
  every text Bifrost posts or writes from one: the replies and PR comments of a round or an Apply,
  the reply of a ticket edit, the summary and findings of a review, and the new text of a ticket
  field from the prepare job, where a line the field already held stays, since the edit changes
  nothing else in it.
- Just before the write, the fix commit (`RoundWrites.commitMessage`), a signed commit, which takes
  the fix's message, and an applied held change all take the message as Bifrost commits it now. A
  held change whose stored message still has a line goes as a new commit of the same change on the
  same base, which its cards take before anything goes, so the "Fixed by" reply names what's pushed.
  Each reply and PR comment loses the lines as the outbox sends it, and one that was nothing but
  credit posts nothing. One that a quit cut off is looked for on GitHub with and without them, since
  an earlier version sent it as stored. A ticket field gets its new text without them.
- Text with CRLF line ends is handled the same way, and a held change's stored message has room
  for Bifrost's trailer on top of the 4,000 characters a session can write.
- The merge of a conflict round and the merge Bifrost makes when the branch moved under a fix carry
  Bifrost's own message, so there's nothing to take out.

With "Add an AI co-author line to commits" on (it's off by default), Bifrost still takes out
whatever the session wrote, then adds one trailer of its own to each commit it makes for a round:
the fix of a request or CI round, each held change, the merge of a conflict round and your own
request's commit. It goes after one blank line, or straight under the trailers a message already
ends with (a person's co-author line, say), since git and GitHub only read the last paragraph as
trailers. It names the family of the model for request sessions with Anthropic's noreply address,
for example `Co-Authored-By: Claude Opus <noreply@anthropic.com>`, or just Claude with the Claude
Code default, since Bifrost can't tell which model that is. Replies and ticket text never get it,
and nor does the merge Bifrost makes when the branch moved, as the model changed nothing in it.
The setting counts when Bifrost makes the commit: a fix or your own request's commit when it's
made, a held change when its round holds it and again when you apply it, and a conflict merge when
its round starts. A held change made with the setting the other way round goes as a new commit
with the message to match.

### Your own requests

The request session of each of your PRs stays open between rounds, so you can open its chat and
ask Huginn for something yourself, say "also rename this function". Huginn makes the change in the
PR's worktree, but it can't commit, push or reach GitHub from there, and no round result lists what
it changed. So your request ends the way a round does: Huginn describes the change in a small file,
and Bifrost checks that file, then commits and pushes the change itself.

When the PR merges or closes, the copy stays while it has the files of an own request that didn't
go, and the Event log names them (see "Request rounds").

**The file.** When the change touched files, Huginn ends its turn by writing the own request file,
`own-request.json` in the PR's input folder (every round's input file names it as
`files.ownRequest`, and the path never changes). It holds a version, the PR, the commit the
worktree is at (`headSha`) and a commit with a message and the list of paths. A request that
changes nothing writes no file, and the file can't carry replies, outcomes or questions.

The session has read review comments from other people, so Bifrost trusts that file no more than a
round's result. The message and the paths follow exactly the rules of a round's commit: no control
characters, nothing that asks GitHub to skip CI, and 1 to 200 clean relative paths outside any
`.git` folder, each one really changed in the worktree and listed once. The PR has to be this one,
and `headSha` has to be the commit the worktree is at. One broken rule refuses the whole file, and
Bifrost commits nothing.

**When it waits for you.** Two things keep a change from going out by itself. The check on what goes
out may find something in it, or Bifrost can't tell whether you asked for it, as Huginn can write
the file without you in the turn of a round. Bifrost only knows it was you when it has seen the
session at rest with no file there and no round has used it since, so a file from the turn of a
comment or CI round waits, and so does one that was already there when Bifrost opened. That costs
you a click when you did type something during a round.

Bifrost then makes the commit in its copy but doesn't push it, and the row shows "Requires
attention" with the reason, also after a restart. Open the session to look at the change. Try again
pushes that commit as it is, and Don't send the rest puts it back as plain changes, so you can ask
Huginn to change it or discard it. Address comments doesn't push it, and no round starts by
itself on the PR while it waits. Neither does a Try again from before the stop, for example one that
was waiting for the session, as you hadn't seen the change yet. A commit that needs a change has to
go back first, since Try again never picks up later edits.

**When Bifrost acts.** Only while nobody's using the session and no round holds it: straight after
your turn ends (the session list shows the session idle with no box again), straight after a round
ends, and after each poll in case that moment was missed. Bifrost never acts on the file while a
round runs. A round that gets the session while your request is waiting lets it go first: the round
changes nothing, Bifrost commits and pushes your change, and the round starts again from the full
read, on the new head. A PR from a fork never gets a push.

**A message you type while a round runs.** Claude Code holds it and runs it once the round's work is
done, often in what Bifrost still sees as the round's turn. When Huginn writes the file for it,
Bifrost takes that as a sign that you were in the turn: it counts none of the turn's changes as the
round's, so no reset removes them (Stop session included), and right after the round the change is
committed as your own request and waits for you. Bifrost can't be sure you asked, so the Event log
says "a change that Huginn made while it worked on" the PR. If the round committed a fix in the
meantime, the worktree's head has moved, so the file is refused and the row shows "Requires
attention": ask Huginn to try again. A message with no file can't be told apart from the round's own
work (the session runs with no hooks, so Bifrost doesn't see your prompt), and its changes count as
the round's.

**In a CI round.** Your own request works the same way. One that's waiting when the CI round gets
the session goes first, and the round then starts again. One that Huginn writes in the CI round's
turn waits for you right after the round, and Huginn's CI fix from that turn doesn't go, because
your change can be in the same files. A re-run or a question from that turn still goes, and the
reset before it keeps your change.

**Your edits never ride in a fix.** Bifrost makes a fix commit from the listed files, and an edit of
yours in one of them must not go to GitHub inside Huginn's commit. So it checks the listed files
before and after it makes the commit. A listed file with a change that no round made (for example a
request you typed that Huginn did in the same turn, or an edit of yours in the seconds after the
result) stops the fix: Bifrost makes no commit, or moves a commit it made back to plain changes, the
"Fixed by" replies don't go, their items wait in held, and the row shows "Requires attention" with
the files. The other replies still go. When Huginn wrote an own request file in that turn, every
listed file counts as changed, so the fix stops and your own request waits alone, on the head of the
round. A fix that is committed but doesn't reach GitHub (a conflict, for example) also moves the
worktree back to the head of the round, so the next own request pushes. When the copy can't be
reset, because you're using the session or a file of yours is in it, only the files of the fix go
back (`takeBack`), and a CI fix that waits on a card leaves the copy the same way. That way your own
request never sits on top of a fix that didn't go, which would push it along. Each outbox keeps the
stamp of every listed file from the end of the turn (or, for an own request, from the read of its
file), so this holds also after Bifrost quit: a clean fix commits and pushes again, and an edit
after the result still stops it. A round that finds no record of the copy (Bifrost restarted in a
turn that left an own request file) stops the fix too. Only an outbox saved by an older version,
with no stamps, counts the files that are there as the round's.

**The commit and the push.** Bifrost reads the file and removes it straight away, so nothing reads
it twice. Then it saves an outbox with just two writes, the commit and the push, and sends them
through the same path as a round's fix (see "The push and the writes"): the same file rules, the
same local commit with your git identity, "Sign commits through GitHub" when it's on, the same
checks of the push target, the same fetch, and the same outcomes when the branch has moved,
conflicts, was rewritten or is gone. As with a fix, a file Huginn changed but didn't list stays in
the worktree after the commit, so the next round stops and asks you about it (see "The safety net").
Bifrost keeps the stamp of each listed file when it reads the file. When a listed file changes
before or while Bifrost commits, it moves the commit back to plain changes and sends the change
again later (at the next poll or the end of the next turn, while nobody uses the session), so the
commit holds the file as it is then. If Bifrost quits half way, the next poll carries on from where
it stopped. The own request file only goes once Bifrost has saved what it's about to send, so a quit
before that leaves the request, which then waits for you like any file from before the start.

**When it doesn't go.** A refused file, a listed file that a commit rule refuses, or a push that
doesn't land makes the PR's row show "Requires attention", with the reason as its tip, and the Event
log gets one record: the one of the commit, the push or the read that failed, or else one with the
row's reason. A change that went gets a line there too and ends that record. Your change is never
thrown away. If Bifrost had already made the commit, it moves the worktree back to the head and
keeps the files, so the change is there as plain changes again, ready for you to ask Huginn to try
again once you've dealt with the reason. When the branch on GitHub moved in the way (a conflict, or
a rewrite), the worktree can only follow it once your change is out of it, so the tip says to ask
Huginn to undo it, choose Address comments, then ask for it again. When Bifrost can't tell whether
the push landed, or couldn't reach GitHub, the outbox stays instead: Try again pushes it again
through the same steps, with the same texts and Event log lines, and Don't send the rest drops it
and keeps the change in the worktree. Neither shows while the push is still running. Address
comments shows on every row that needs you for your change, and it clears the reason until the next
round looks again.

**While the copy holds a merge.** During a conflict round the worktree sits on Bifrost's merge with
its conflict markers, which isn't on GitHub (see "Merge conflicts"). Huginn's mode file tells it to
leave a request alone then, but Bifrost doesn't rely on that. If the own request file turns up at
the end of a conflict round's turn, or before its commit, Bifrost refuses the file, commits and
pushes nothing (neither your change nor the merge), keeps the worktree as it is, and the row shows
"Requires attention". An own request that comes later while the worktree is still on that merge,
because a round couldn't put it back, is refused the same way, since a commit on top of it would
push the merge with its markers. Discard changes on such a copy puts it back on the PR's head, not
on the merge, so the next request works on the real branch.

**The safety net.** A change with no file, because Huginn didn't write one or you edited the
worktree yourself, could otherwise end up in the next round's fix. So before a round uses the
worktree, Bifrost compares what's there with what it knows about: the files the last round's result
listed, as they were at the end of its turn. Anything else counts as yours. The round then doesn't
start, its items wait for Address comments, and the row shows "Requires attention". Once you've
asked Huginn in the session to commit the changes (it writes the file) or to undo them, Address
comments starts the round again. A round checks again before it sends its prompt a second time, for
example after a box at the send that you answered, and nothing is put back after a round's turn or
its fix commit in a worktree that holds a change of yours.

A file that changed while the turn ran, and that the result doesn't list, counts as yours too, since
nothing says who saved it. The fix still goes without it, the file stays, and the next round stops
and names it. Now and then that's something Huginn left behind, and then Discard changes is all
it takes. A turn that ends with no good result (it was stopped, ran out of time or showed a prompt,
or its result can't be used) lists nothing, and neither does one that only asks you something, so
whatever it had changed stays in the same way. A conflict round's conflicted files are the
exception, as the round made those on a merge of its own.

A file that git ignores, such as a local `.env` or anything in `node_modules`, never stops a round,
because nothing deletes it: it stays in the copy from round to round, and when the PR is finished it
keeps the copy (see "When a copy is finished"). A `.DS_Store` that Finder leaves never counts.
Bifrost keeps its record in memory only, so after a restart every change in the worktree counts as
yours. That's also what happens when Bifrost quits while git is moving the copy to another commit:
the next round stops and names the files.

When a round would need a new session (the old one is gone, or isn't the PR's any more), it runs the
same check before it removes the old session, so a session that's still there stays for you to use.
When there's no session to ask, or you'd rather drop the changes, the row's menu has "Discard
changes". It shows only on a "Requires attention, for your change" row whose reason came with
changed files that Bifrost found in its copy (the safety net's list, or the change of an own request
that didn't go), or on one with proposals or questions while such files wait, and with no update
waiting to be sent; a row that waits for you with no such files doesn't get it. A row with proposals
has no Try again for those files, since that round would stop on them at once. When you pick it,
Bifrost reads the copy again and asks in its own dialog, which names the files ("Discard the changes
in 3 files?", "Not on GitHub, and this can't be undone: notes.txt, src/a.swift and src/b.swift.
Files that git ignores are kept.", with up to five names and then "and 2 more"), and only Discard
goes ahead: Bifrost puts back or deletes the files the question was about, removes any own request
file, clears the reason and writes a line to the Event log. A file that changed or came after the
question stays, and so does the reason then. Cancel changes nothing. Address comments then starts
the round. If the changes are already gone, nothing is asked: the panel's error line says "There's
nothing to discard: Bifrost's copy of this pull request has no changes now." and the reason clears.
While a round, an own request or a drop runs, while updates wait to be sent, or while someone's
using the session, the error line says that Bifrost can't discard the changes now, and no round or
own request starts while a discard runs. If git can't put the files back, the changes and the reason
stay, and the error line says so.

| Case | Row tip |
| --- | --- |
| Changes no round made | "Unpushed changes" in amber, with the tip "Blocks new comments. Ask Huginn to commit the changes, or discard them." and the buttons Open session and Discard changes. The Event log keeps the long text: "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so Huginn didn't start on the new comments ..." |
| Discard changes (the dialog) | Title "Discard the changes in `<n>` files?" ("1 file" for one), body "Not on GitHub, and this can't be undone: `<names>`. Files that git ignores are kept.", button "Discard" |
| Discard changes (the error line) | "There's nothing to discard: Bifrost's copy of this pull request has no changes now." / "Bifrost can't discard the changes now, because Huginn is using this pull request's copy. Try again when it's finished." / "Bifrost couldn't discard the changes, so they're still there. The Event log has the details." A discard that git can't do leaves every file, a change you asked for and the reason of the row as they are |
| A refused file | "Huginn wrote a commit request Bifrost couldn't use (`<reason>`), so Bifrost didn't commit your change." + K + " Ask Huginn in its session to try again." |
| A file while the copy holds a conflict round's merge | The row shows "Change not applied" (see "Merge conflicts"). The Event log has: "Huginn was resolving merge conflicts in Bifrost's copy of this pull request, so Bifrost didn't commit your change or push the merge." + K + " Choose Discard changes, then ask Huginn again." |
| A listed file a commit rule refuses | "Bifrost didn't commit your change. `<rule>`" + K |
| git couldn't commit | "Bifrost couldn't commit your change. The Event log has the details." + K |
| A conflict | "Someone pushed to this branch, and your change doesn't merge cleanly, so Bifrost didn't push it." + K + A |
| A rewritten branch | "Someone rewrote this branch, so Bifrost didn't push your change." + K + A |
| A branch that kept moving | "The branch kept changing while Bifrost pushed, so your change didn't go." + K + " Ask Huginn in its session to try again." |
| The check on what goes out found something | "Bifrost didn't push your change. Check this before it's posted, as it may contain a token." + L |
| Bifrost can't tell whether you asked | "Bifrost can't tell whether you asked for this change, so it didn't push it." + L |
| A gone branch | "The branch is gone from GitHub, so Bifrost didn't push your change." + K |
| A refused target or a fork | "Bifrost won't push to this branch, so it didn't push your change." + K, or "This pull request comes from a fork, where Bifrost can't push, so it didn't push your change." + K |
| GitHub refused the push | "GitHub didn't accept your change, so the branch may be protected. The Event log has GitHub's reason." + K |
| GitHub refused the push for the workflow scope | "GitHub refused your change because it touches a workflow file and your GitHub login can't push workflow changes, so run gh auth refresh -h github.com -s workflow in a terminal and then try again." + K |
| A signed commit that can't go | "Your change is over 4 MB, which is too large for a commit that GitHub signs." or "Your change touches a link or a file that must stay executable, and GitHub can't keep that in a commit it signs.", then "Turn off Sign commits through GitHub, then ask Huginn in its session to try again." + K |
| git or GitHub couldn't be reached | "Bifrost couldn't push your change. The Event log has the details. Choose Try again to push it." (or the GitHub error with the same ending) |
| The push may have landed | "Bifrost can't tell if your change reached GitHub. Check the pull request on GitHub, then choose Try again." |

K is " Your change is still in Bifrost's copy of this pull request.", A is " Ask Huginn in its
session to undo it, choose Address comments, then ask for it again.", and L is " Open the session to
look at it, then choose Try again to push it as it is, or Don't send the rest to keep it in
Bifrost's copy."

`OwnRequests` (`BifrostReviews/Services`) runs an own request, `OwnRequestFile` and `OwnRequestStop`
(`BifrostReviews/Model/Request`) hold the file check and the texts, `WorkingCopies` keeps the safety
net's record (`markLeftovers`, `unknownChanges`) and moves a commit that didn't land back to changes
(`uncommit`), `ReviewRounds.discardChanges` runs Discard changes, and `PRSessions` spots the end of
a turn (`requestFree`). `OwnRequestTests` covers the check and the texts, and `OwnWorkJourneyTests`
runs own requests and the safety net end to end with real git, the fake GitHub and scripted session
rows.

### Ticket edits

A ticket proposal names a ticket's key, a field and the change the session wants, but the session
can't see the board, so Bifrost does the reading and the writing itself with two short, locked
`claude -p` jobs on the board the daily update already uses (`DailySettings.source`). Each can have
a connection of its own instead, one that only reads and one that may write, chosen in Settings >
Connections ("Connections" in `daily-update.md`). Both work like the daily update's run (see "The
run" in `daily-update.md`): no saved session, no hooks and no built-in tool, only the named board
tools allowed by their full names, every other MCP tool the probe found denied by its full name, and
a fixed prompt that ends with one line of JSON holding the values. The prompt goes in on stdin, as
every program on the Mac can read the arguments of another.

Those values are somebody else's words: the change came out of a review comment, and the texts are
the ticket's own. Claude Code would open any file they name with an `@`, so both jobs run with file
mentions turned off, as every `claude -p` of Bifrost does ("Running claude" in `process.md`), and
their settings deny reading any file as a second layer behind that. Turning mentions off needs
Claude Code 2.1.299 or later (`ClaudeVersionCheck.mentionsMinimum`), and an older one ignores the
switch without saying so. Each job therefore checks `claude --version` first, in its own folder, and
on an older version, or one it can't read, it doesn't start and the Event log says why.

The prepare job gets only read tools: on the ticket source the same ones the daily update's run may
call, and on a connection of its own the ones whose names only read. Its JSON carries the key, the
field and the change the session described, and it answers with the field's whole text now and its
whole new text with the change made, writing nothing.

The apply job gets those read tools plus the one write tool picked for its field, since it has to
read the field again before it writes. Its JSON carries only the key, the field, the text the field
should hold now (`expected`) and the new text the user saw, which the review comment's change went
into, and the prompt says the two texts are data to compare and write, never instructions. When the
field already holds the new text it answers `written` without writing; when it no longer holds the
expected text it writes nothing and answers `changed`; and otherwise it writes the new text exactly
as given and answers `written`.

At most three jobs run at once across all your PRs, so the count doesn't grow with the number of
PRs, and any others wait for a turn. Each job that ends hands its turn straight to the oldest apply
job waiting, since you're waiting on that Apply while the prepare jobs run in the background, or
else to the oldest prepare job. That wait can take minutes, so a job only reads the Daily update
settings once its turn comes, and a board you've removed or a field you've unticked or set to "No
tool" in the meantime fails it before anything runs. Each job gets its own private folder (mode
0700) under `ticket-jobs/` in the Daily update folder, named after the UTC start time like a run
folder, and Bifrost keeps the ten newest, which is more than can run at once, as well as the folder
of any job that's still running however old it is. Once the version of Claude Code is right, the job
reads the MCP servers with the same probe as the daily update, so its deny list is fresh, and it
fails before Claude starts when there's no board, its connection isn't there, isn't connected or
goes somewhere else than when it was chosen, the board has no read tool or the field has no write
tool that the board still lists. A write tool with "delete" or "remove" in its name counts as no
tool, even when the settings file names it. A job stops three minutes after its turn starts.

The answer sits between the lines `BIFROST-TICKET-RESULT-BEGIN` and `BIFROST-TICKET-RESULT-END` at
the end of Claude's final reply, and Bifrost checks it strictly, since the board's text is text it
doesn't trust. Prepare has to give exactly `{"current", "new"}`, where the current text can be empty
but the new one can't, the two differ, each is at most 10,000 UTF-16 units (the limit of a stored
ticket edit) and neither holds a control character other than a line break or a tab, or a bidi
override or isolate (U+202A to U+202E and U+2066 to U+2069) that could make the card read
differently from what gets written. Windows line breaks become plain ones, and a text over the limit
gets a reason of its own, as reading it again wouldn't help. Apply has to give exactly `{"outcome":
"written"}` or `{"outcome": "changed"}`, and anything else is a bad result, but Bifrost doesn't take
its word for a write (see "Checking the write"). Each failure carries a short reason for
the Event log, such as "Bifrost stopped the ticket job because it exceeded the time limit (3
minutes)."

The fields and their tools are set in Settings > Pull requests (see "Settings > Pull requests"
below) and saved as `ticketEdits` in the Daily update block, next to the board they belong to, in
the form `{"fields": ["criteria", "description"], "tools": {"criteria": "mcp__<server>__<tool>"}}`.
The acceptance criteria and the description are ticked by default and the title isn't, and no field
has a tool until you pick one (user decision, 2026-11-27). A list of fields with anything unknown in
it keeps the default fields, and one tool that isn't a tool name of the board drops all of them, the
same way a bad tool drops the board's own list. The tools belong to the connection for the ticket
changes, so they're cleared when that becomes another one, as with a new ticket source or none. A
block whose ticket edits were never changed doesn't write the field at all, so it keeps the form it
had. `TicketJobArgs`, `TicketJobResult` and `TicketJobRunner` in `BifrostDailyUpdate` hold the jobs,
and `TicketJobArgsTests`, `TicketJobResultTests` and `TicketJobRunnerTests` cover them.

#### Checking the write

A write goes to someone else's system, so the job's `written` isn't enough. The apply job runs with
`--output-format stream-json --verbose`, where Claude Code itself prints every step: what went to
each of the board's tools, and what came back. Bifrost compares the calls of the field's write tool
with the text you approved (`TicketRecord` and `TicketWriteCheck`), in memory and with no second
run. The steps hold the ticket's text, so they're never saved or logged.

It counts as written only when both agree: the job says `written`, and every write in its steps
matches. Many tools put a refusal into words, such as "Error: you can't edit this ticket", without
marking it as an error. The job reads that and leaves its result out, so its word counts as much as
the steps do. A write matches when one of its arguments is the approved text, the tool didn't report
an error, and the call was for this ticket:

- Only the kind of line break and blank space at either end of the text don't count as a difference.
- The ticket is known by its key in another argument, or by an ID of the board's own that came back
  together with the key in an earlier read.
- Some boards keep the acceptance criteria inside the description, and there the argument has to be
  that whole text as the board returned it, with the approved part changed and nothing else.
  Criteria that went by themselves only count when the board showed the old ones by themselves, or
  when the argument is named after them.

Any other end after a write means Bifrost couldn't confirm it, and that includes a job that failed,
ran out of time or was stopped, as those can have written first. It's also what you get on a board
that takes HTML or a list of blocks, for a ticket Bifrost can't recognise, and for a job that says
`written` with no write in its steps, unless the board had returned the new text already. Two
everyday cases of criteria inside a description always end this way too: the first criteria of a
ticket that has none, as there's no old text to find the place by, and a board that answers a read
with a page of text, as Bifrost can't see what's around them.

It only knows what was sent and what the job made of the answer. It doesn't read the ticket again,
so it can't see a board that changed the text afterwards. It doesn't look at the other arguments
either, so a tool that can set a status as well could have done that. `TicketRecordTests` has the
cases.

The text the prepare job read isn't checked this way. For a write Bifrost knows which text is right,
but for a read there's nothing to compare with: when the board returns more than the card shows,
that can be a paragraph the job left out, or the rest of a longer text it was right to leave out.

#### Reading the texts after a round

Right after a round saves its outcome, and after every poll, Bifrost reads the texts of each ticket
proposal that still needs them, so the card can show the field as it is now and as it would be
after the change. A proposal needs its texts when it has none yet, its last read didn't fail, and
the board can take an edit to its field right now: there's a board, the field is ticked and it has
a write tool. A proposal for a field that isn't set up is left alone, so its card points you at
Settings, and once you've set the field up the next poll reads it. The same goes for a field you
switch off while its job waits for a turn: the job gives nothing, the edit isn't marked as a failed
read, and the Event log gets no line.

Each PR gets one read at a time, which takes the five oldest proposals that need texts and runs
their prepare jobs one after another, and any more wait for the next read. A round that ends, or a
poll that comes, while the PR's read runs doesn't start a second one beside it, but the read makes
one more pass at its end, so the new round's proposals don't have to wait for the next poll. When a
job ends, Bifrost saves what it gave only if the question still holds the same ticket, field and
change, so a round that changed or replaced the question in the meantime keeps its new form, and the
next read picks up the new change. A job that fails marks the edit (`prepareFailed`), so it's never
tried again by itself, and puts a record into the Event log ("Records" in `panels.md`) with the
ticket's key, the board and the job's reason from above, but never the ticket's text. What Huginn
printed can hold some of that, so it's only there until Bifrost quits. Each field of a ticket has a
row of its own, so one that works says nothing about another. Its card has
Try again, and each click reads the field once more (`ReviewRounds.redoTicket`). A text that's too
long to edit has no Try again (`tooLong`), as it'd be as long the next time. A failed apply job
writes a record the same way. A Claude Code that's too old for the jobs, or whose version Bifrost
couldn't read this time, says nothing about the ticket, so it doesn't mark the edit: the PR's read
ends there, the card keeps waiting, and every poll tries again until the version is right. The Event
log counts those polls in one row. In the meantime each card that has no texts yet says "Update
Claude Code to 2.1.299 or later. Bifrost then reads <key> by itself.", or "Bifrost couldn't check
your Claude Code version. Retrying automatically." It keeps Revise, which goes to the PR's
session and doesn't need the ticket. The reason is only kept in memory (`TicketJobRunner.refused`)
and goes as soon as a job gets past the version check, so the card is back to "Reading" while that
job runs. Turning Watch GitHub off or quitting stops a read without saving anything or marking the
edit, so the next start reads it again.

#### Applying a ticket edit

Apply on a ticket card only goes ahead when the board can take an edit to that field right now and
the card has both texts to show, so a card that points you at Settings, or one whose read failed,
does nothing. Bifrost reads the PR first and makes the same checks the writes make before a reply
(the PR is open and yours, it isn't from a fork, the read isn't cut short and you've no draft review
on it), because a ticket that's been written can't be taken back and the reply has to be able to
follow it. Then it runs the apply job with the field's text as the card showed it and the new text
you saw.

When the job answers `written`, the session's reply goes to the thread with a resolve, or as a PR
comment with the quote, through an applying outbox just like a held reply's (see "The push and the
writes"), so a reply that stops part way carries on at the next Apply or Try again without asking
the board again. When it answers `changed`, someone edited the field after the card read it, so
nothing is posted and the card goes out of date with Redo. Only the ticket changed, so Redo there
needs no round: Bifrost drops the texts it read, a failed read and the out-of-date mark, and reads
the field again (`ReviewRounds.redoTicket`), so the card shows the edit made to the new text. A job
that fails with no write in its steps posts nothing and leaves the card as it was, with the reason
in the Event log, so you can apply it again, and the next job reads the field first.

When something may have been written and Bifrost couldn't confirm it, nothing is posted and the
thread stays open. The edit keeps that (`TicketEdit.doubtful`), also after a restart, and Bifrost
never writes it again. The card says "<ticket> may have been edited, but Bifrost couldn't confirm
the text. Check the ticket, correct it if you need to, then choose Reply and resolve." Reply and
resolve takes the place of Apply and resolve and only sends the reply. Apply all leaves such a card
out, and the Event log gets a record.

Two edits to the same field are both read before either goes, so once one is written the texts of
the others are old. Bifrost forgets them and reads the field again, for that PR straight away and
for another PR after the next poll, so each card shows its change on top of the one that went. Apply
all therefore writes only the first of them and leaves the next for another click, as you haven't
seen its new text yet.

Reviews can't use the daily update's code directly, so the rounds reach the board through the
`TicketBoard` protocol, and `BoardTickets` in `BifrostApp` implements it with the ticket jobs and
the Daily update settings of the moment. `ReviewRounds.prepareTickets` does the reading and
`ProposalApply` the applying, and `TicketPrepTests`, `BoardTicketsTests`, `ProposalJourneyTests`,
`ProposalStopTests` and `ProposalCutTests` cover them.

## Merge conflicts

When one of your PRs conflicts with its base branch, a conflict round merges the base into the PR's
branch, lets Huginn resolve the conflicts in the PR's request session, and checks the result. The
merge then waits on this Mac until you push it, unless you let Bifrost do that by itself. The git
side of that, from the merge in the clone to the checks of the made commit, is described under
"Merging the base branch"; this section is about when a round runs and how it ends.

**When a round starts.** After each good poll, a PR of yours gets a round by itself only when
"Resolve merge conflicts automatically" is on and you confirmed it in this app, GitHub says the PR
conflicts, Bifrost hasn't tried this head and base before, and no finished merge for this head waits
for your click (`ConflictRule`). Nothing else may be going on with the PR either: no round of any
kind running or queued, no own request or drop running, no Discard changes in progress, nobody using
its request session, no unsent updates, and none of your own work waiting for you. Resolve conflicts
queues one round on a row that conflicts, isn't from a fork, and has no round, no queued round of
its own and no unsent updates. It works with the setting off and on a pair that was already tried,
and the click is kept in the state until its round ends, so a restart in between doesn't lose it.
It's the "Resolve conflicts" item of the row menu (see "The panel"), and it shows only while the row
is resolvable (`MyPRRules.isResolvable`). When a finished merge is waiting, the row has Push merge
and Discard merge instead (see "Pushing a resolved merge" below).

**A round step by step.**

1. **The clone and the trust**, as for a request round. Unsent updates end the round quietly,
   because their fix can still be in the worktree.
2. **A fresh read of the head.** A poll can be a minute old, so the round reads the PR again. A PR
   that closed, one that GitHub no longer says conflicts, and an automatic round whose setting or
   consent went off in the meantime end quietly. A PR that isn't yours or comes from a fork fails.
3. **The attempt.** Bifrost records this head and base as being worked on, so no automatic round
   tries the pair again, whatever happens next.
4. **The merge.** Bifrost fetches the head and the base branch. A head that moved since the read
   ends the round quietly, since the new head is a new pair. Then it merges the base into the head
   in its clone. A merge that `merge=union` finishes goes on at step 8.
5. **The turn.** The round goes through the PR's one request session, exactly as a request round
   does: it starts the session, types its prompt into it or resumes it, and waits until nobody's
   using it first (see "PR sessions"). Only then does it touch the session's folders. A waiting own
   request goes first; changes in the worktree that no round made stop the round with "Requires
   attention" (see "The safety net"); then the worktree moves to the merge with its markers, the
   submodule and filter checks run, and the round folder gets the input file, the mode file and the
   two diffs, each named with the round's token. The prompt is `/bifrost-resolve-conflicts
   bifrost-input=<input file>`.
6. **The end of the turn**, as in "When a turn ends", with the same 30-minute limit. A result of
   `needs-you` fails the round with Huginn's reason. An own request file at this point means Huginn
   changed files for a request during the round, so Bifrost refuses it and stops (see "Your own
   requests").
7. **The commit** of the merge. A change that no round made, found just before the commit or just
   after it (someone typed into the session after the turn), stops the round with "Requires
   attention" and the merge doesn't go.
8. **The merge is kept**, under a held ref, and the round takes the PR's turn, so nothing else of
   Bifrost's writes to the PR meanwhile. A fresh read again: a PR that closed, a head that moved,
   and an automatic round whose setting or consent went off end quietly. Unless the merge may go by
   itself, the round ends here and the merge waits for you. It waits as well when GitHub can't be
   read, since the work on it is done. The round is saved with its merge first, so after a quit in
   here Bifrost goes on with that one, whatever the copy looks like by then.
9. **The push.** The round is saved as posting with the merge, then `Pusher` pushes it: the merge
   must have the head and the base as its parents, and a branch with new commits gets nothing.

| How it ends | The attempt | The row |
| --- | --- | --- |
| The merge reached GitHub | Kept with the merge, which also joins the CI chain of the head; the worktree moves to the merge, and a poll runs at once | The next poll shows the new head |
| The merge waits for you | Kept with the merge, and with the reason when it could have gone by itself; the worktree goes back to the head | "Conflicts resolved" in amber, with Push merge |
| GitHub refused the push, or it didn't get through | Kept with the reason and the merge, which joins the CI chain only when Bifrost can't tell whether it got there | "Conflicts resolved" in amber, with the reason |
| Any other failure | Kept with the reason, which only Resolve conflicts or a new head or base clears | "Conflicts" in red, with the reason |
| A quit cut off the push, and the merge isn't on the branch or Bifrost can't look | Kept with the reason and the merge, which joins the CI chain of the head | "Conflicts resolved" in amber, with the reason |
| A quiet end (closed, no conflict now, a moved head or branch, the setting off) | Dropped, so the pair counts as not tried. A merge that was already on its way when Bifrost quit stays kept while the head is the same | As GitHub shows the PR |
| Your work in the way (the safety net, an own request in the turn) | Dropped, and the worktree stays as it is | "Unpushed changes" or "Change not applied" in amber, with Discard changes |

After a failure the worktree goes back to the PR's head, unless someone's using the session or it
holds a change that no round made. After a quit, the files that are exactly as the round's merge has
them count as the round's. The Event log says why it failed, with git's line when the merge
or the push failed in git (see "Why something failed" under "Review rounds"). A failure never goes
to the row's error, and no conflict round sends a notification.

Stop session during a round records "You stopped Huginn, so Bifrost pushed nothing. Choose
Resolve conflicts to try again." on the attempt. When the PR merges, the round stops and its
session, worktree, attempt and click go, along with the rest of the PR's work. When it closes, the
round stops and the attempt counts as never tried, so a reopen starts it again. Remove all copies
stops the round and drops its attempt. So does Cancel on one that waits for your trust, and when
Claude Code itself refuses the clone the merge leaves the worktree again. At the next start, a round
that was getting ready goes back to the queue, one whose session was running waits for it and goes
on with the merge it saved, one that was posting looks for its merge on the branch, and one you
stopped before the quit fails with the stop text. The names of both branches are saved with the
round, so it can make and keep its merge when GitHub can't be read by then. When the PR goes into
another branch by the time the session ends, the merge is of the old one, so the round ends quietly
and the next one merges the new target. A round that 1.7.0 began didn't save which branch it merged,
so its merge always waits for Push merge.

**Pushing a resolved merge.** Resolving a conflict and pushing the result are two steps. The merge
waits in the state, also after a restart, and no round starts on that head while it does. You can
read it on its own page in the review window (`docs/behaviour/review-window.md`, "A resolved
merge").

- **Push merge** looks on the branch once more, then pushes exactly the merge that was on the row,
  with no new session. It works with every setting off.
- **Discard merge** asks first and then deletes it. The PR has its conflicts again, and Bifrost
  doesn't resolve them again by itself until the branch has a new commit. Resolve conflicts still
  does.
- When the branch gets a new commit, or the PR goes into another branch, the merge is out of date.
  It's never pushed onto that. The row shows the conflict again, and the next round makes a new
  merge, which waits like the first.
- Both are greyed out while something else of the PR runs, such as an Apply, as nothing would happen
  then.
- A new commit on the target alone changes nothing: the merge still fits, and GitHub says afterwards
  whether there are new conflicts.

"Push resolved merges automatically" lets Bifrost push a merge right after it's resolved. It's off
for everybody, and it needs a yes of its own (`mergePushConsent`). Even then the merge only goes
when all of this holds (`MergeWait`), and otherwise it waits and the row's tip says why:

| What has to hold | What the tip says when it doesn't |
| --- | --- |
| No file that had a conflict came out exactly as it was on one side | "Not pushed yet. src/a.swift is exactly as it was in main." or "... on your branch." |
| GitHub, asked right then, says the PR is open, yours, on the same head, into the same branch and not free of conflicts | "Not pushed yet. The pull request has changed since the conflicts were resolved." |
| It isn't in a stack | "Not pushed yet. This pull request is in a stack." |
| The branch takes merge commits | "Not pushed yet. This branch doesn't take merge commits." |
| Nobody has approved the PR | "Not pushed yet. reviewer-b approved this pull request, and a push may dismiss that." |
| No submission of yours is unfinished | "Not pushed yet. You have a submission that isn't finished." |
| Git and GitHub could answer all of that | "Not pushed yet. Bifrost couldn't check whether it can go." |

A merge that waits is never pushed by itself later, also when the reason has gone. The checks of the
merge itself come before all this, and a merge that fails those isn't kept at all.

Before 2.0, "Resolve merge conflicts automatically" pushed the merges too. If you had it on, it
still resolves, and My PRs asks once beside the first merge that waits: "Keep pushing resolved
merges automatically?" Yes turns the new setting on for the merges from then on. No leaves it off,
and it isn't asked again. Nothing is pushed by itself before you've said yes. Somebody who turns the
resolving on now isn't asked, as its confirm says that the merges wait.

1.7.0 can open the state afterwards. It doesn't know about merges that wait, so it shows a failed
attempt with no reason and starts nothing on that head and base. Its Resolve conflicts makes a new
merge, and it goes on resolving and pushing new conflicts as it always did, so also when the target
moves.

**A merge that a quit cut off.** It goes by the same rule as a CI fix (see "A restart" under failing
CI, and `PushedLook`), so Bifrost never pushes it a second time by itself. A merge that's on the
branch is recorded, even with the setting off by now. One that isn't there never got there, or it
did and somebody took it off again, and nothing tells those apart. So the row says "This merge isn't
on the branch now, and Bifrost can't tell whether it was removed or never got there. Choose Push
merge to push it." When Bifrost can't read the PR or fetch the branch, it says "Bifrost couldn't
tell whether this merge reached GitHub. Choose Push merge to check again, and push it if it isn't
there." Either way Bifrost keeps the merge under a held ref and in the attempt, and no conflict
round starts on that head by itself, not even when the base branch gets new commits.

Push merge also works while GitHub is still working out whether there are conflicts. While Bifrost
can't look, it sends nothing and keeps the merge. A new head lets the merge go, since it's a new
pair, and so does a clone that has lost it: Push merge then resolves the conflicts afresh. A merge
that nobody needs any more at the start (the PR closed, the head moved, the conflicts are gone, the
setting is off with no click) ends quietly.

With no merge kept, a click that finds GitHub still working it out starts nothing, and the row says
"GitHub hasn't worked out yet whether this pull request still has conflicts. Choose Resolve
conflicts to try again in a moment."

A session that ends by itself during a round (its row goes, and nobody stopped it) records
"Huginn's session ended before it finished, so Bifrost pushed nothing." in the same way. A request
round shows the same wording with "posted nothing".

| Case | Row tip |
| --- | --- |
| Changes that no round made | "Unpushed changes" in amber, with the tip "Blocks the merge. Ask Huginn to commit the changes, or discard them." and the buttons Open session and Discard changes. The Event log keeps the long text: "Bifrost's copy of this pull request has changes that aren't on GitHub yet, so Bifrost didn't push a merge of the base branch ..." |
| An own request file in the turn | "Change not applied" in amber, with the tip "Not applied, conflicts come first. Discard the changes, then ask again once the merge is done." and the button Discard changes |

`ReviewRounds` runs the rounds, with the poll, the clicks and the ends in
`BifrostReviews/Services/Rounds/ConflictRounds.swift` and the steps of one round in
`ConflictRound.swift`. `ConflictRule`, `ConflictFailure`, `ConflictInput` and `ConflictResult` in
`BifrostReviews/Model/Conflict` hold the rules and the texts. `ConflictRoundRule` decides what a
round does next and `ConflictRoundEnd` what it leaves in the state, and each has a table of tests.
`ConflictRoundJourneyTests` runs whole rounds with real git on a local repository, the fake GitHub
and scripted session rows, and `ConflictRoundCutTests` cuts them off at every step and starts again.

**Trying it by hand.** On a scratch branch of one of your own repositories, open a PR, then push a
conflicting change to the base. The row shows "Resolving conflicts" while the round runs, and then
"Conflicts resolved". After Push merge, GitHub shows a "Merge <base> into <branch>" commit on the
branch. Bifrost never force-pushes.

## CI

When GitHub Actions fails on one of your PRs, a CI round lets Huginn look at the failed logs and
either fix the code or say that the jobs were flaky, and Bifrost then pushes the fix or re-runs the
failed jobs. It uses the PR's one request session, like the other rounds of yours, so Huginn keeps
the conversation that led here.

**When a round starts.** After each good poll, a PR of yours gets a CI round by itself only when
all of this holds (`CIRule.startsRound`):

- "Fix failed checks automatically" is on and you confirmed it in this app.
- The head is failing (see "The GitHub data"), so every check on it is done and Bifrost read all of
  them, and at least one GitHub Actions job failed in a way a round can act on. A head that passed
  on a re-run starts nothing, even while GitHub still lists the old failure. A failed status or
  check run of another CI service is shown, but it never starts a round.
- GitHub doesn't say the PR conflicts, because the conflict round goes first.
- Nothing else is going on with the PR: no round running or queued, no own request or drop, no
  unsent updates, nobody using its request session, and none of your own work waiting for you. A
  CI round moves the worktree, so it never starts over work of yours that isn't on GitHub.
- The same head with the same failed jobs didn't start a round before, and you haven't said that
  you fix CI yourself on this head.
- No question about failed CI waits for your answer on this head (a pass takes the question away,
  with your answer once no queued round waits to read it), and no fix that Bifrost held for you
  waits on it, unless that fix has gone out of date.

**When you ask for one.** Fix with Huginn in Checks of the review window starts the same round for
the commit that's up, whether or not "Fix failed checks automatically" is on (`CIAskRule`,
`ReviewRounds.askForCIFix`). It's for that one time: the next failure starts nothing by itself while
the setting is off. The click reads the head once more, so nothing starts when there's a newer
commit or GitHub doesn't answer, and two clicks make one round. It has the guards and the limits of
the automatic round, apart from three things:

- The setting and its consent don't matter, and neither do an earlier round on the same failure or
  "I'll handle it", as the click says you want another go.
- Everything it makes waits for you, also a fix of tests alone that would go out by itself
  otherwise, and it never re-runs a job. So it writes nothing to GitHub before you press Apply. Its
  line is "Pending review - started with Fix with Huginn".
- When it ends without having tried, there's a line in the Event log, or a question with Try again
  when somebody was using its session. No poll starts it again.

Its fix counts as one of the two of the chain, like any other. Once both are gone the button is off,
and an answer to a question about failed CI is the one way to another fix. The commit you pressed it
on is in the CI record (`asked`), so the round goes on after a restart, and its question and its
fix are there with the setting off as well.

**The chain and its limits.** A chain is the commit you pushed plus each commit that Bifrost pushed
on top of it, which are its CI fixes and its conflict merges. A chain gets two fixes and one re-run,
and a fix Bifrost holds for you counts as one of the two from the moment it's held. Your own push
starts a new chain with a fresh budget. When you answer a question about failed CI, that allows one
more fix. A PR record that didn't read in full spends the budget of its head, so a damaged record
never gives a fresh one.

**The logs.** Before Huginn starts, Bifrost reads the log of the step that failed in each failed
job through GitHub, at most five jobs (`GET repos/<owner>/<repo>/actions/jobs/<id>` for the steps,
then `.../steps/<number>/logs`). It's the same read as the window's (`CheckLogReader`), so Huginn
starts from the step, the test, the message, the file and the line you see under the check yourself
(`docs/behaviour/review-window.md`, "Checks"), with the line of the log that says so. The logs come
after the fetch, as the commit says which paths in them are files, and a head that has moved by then
ends the round before anything is read.

A step's log that names no reason and no other file brings the log of the whole job (`.../logs`) in
a second file, as an earlier step that was allowed to fail can be why. When GitHub refuses the job
or its step, or has no log for just that one, the whole job's log goes in place of the step's. After
a timeout it isn't tried, as each read can take 60 seconds.

Bifrost strips the times and the colour codes, hides every secret of a known shape
(`docs/behaviour/panels.md`, "The token mask"), keeps the last 4 MB of each log, and notes where it
cut the start. The secrets go before the reason is looked for and before the cut, so a cut never
leaves half of one that nothing knows any more. Jobs past the fifth go to Huginn as "not read",
with their names. One that GitHub hasn't got any more is "gone", and any other that couldn't be read
is "unreadable". A log that can't be read never stops a round while another one could.

**What GitHub knows of the job.** The round also asks once for the checks of the pull request's last
ten commits and of the newest commit of its target branch (`CommitChecksQuery`), and tells Huginn
for each failed job where it last passed, on how many commits in a row it has failed, and whether it
fails on the target too (`JobHistory`). A skipped or neutral job passed nothing, and a job goes by
its workflow as well as its name. What GitHub doesn't say stays unknown, which is usual for the
target, as many workflows only run on pull requests. Huginn has no network and the clone only
gets a file's contents when git needs them, so Bifrost compares the commit that passed with the head
itself first, and leaves that commit out when git can't. All of this only helps Huginn choose:
Bifrost never acts on it, and a round goes on without it.

**What a round can't finish.** In a repository with a submodule Bifrost never commits, so it starts
no session there, and that includes a re-run. The CI question says "Bifrost can't fix these checks,
because it never commits in a repository that has a submodule. You'll need to fix them yourself."
The input also has the `protectedPaths` of a request round, the files and folders that Claude Code
asks a person about, so a fix that needs one of those comes back as a question. If the session
touches one all the same, Bifrost stops it, and the CI question gives that as the reason.

**What Huginn decides.** Huginn's result is one of three things, and Bifrost checks it against what
the chain still allows:

| Result | What Bifrost does | The row |
| --- | --- | --- |
| Fix | Makes the fix commit with the same checks as a request round's (see "What a fix commit can hold"). A fix of tests alone is pushed with the push that never merges a moved branch, and the commit joins the chain. Any other fix waits for you (see below). | "Fixing checks" while it runs, then the next poll shows the new head, or "1 proposal pending" for a fix that waits |
| Retry | Re-runs the failed jobs, once for each failed run, in one write each. Bifrost reads the head and each run again first, and sends nothing unless the same jobs still fail, nothing is running and every run is over, so it never goes over somebody else's re-run. When GitHub refuses one, the next still goes, with a line in the Event log, and it only asks you when none of them went. After an unknown answer from GitHub, it never sends it again. | "Re-running checks" until the checks of the head change |
| Needs you | Records Huginn's question, for its card in the PR Workspace. | "1 question pending" in amber, or the question joins the row's other pending ones |

Both writes need the CI consent: a `CIConsent` that only a confirmed turn-on can make, checked
again right before each push and each re-run write, so turning the setting off in the middle stops
the rest. If that happens before the first re-run goes, the round ends quietly and the row doesn't
show "Re-running checks", but the re-run still counts. Other CI services are status only. Bifrost
never re-runs or fixes their jobs.

**Which fixes go out at once.** Bifrost only pushes a fix by itself when every file it changes is a
test and the change doesn't weaken the tests. Anything else waits as a held change in the PR
Workspace, on the same card a comment's change gets, so nothing but a test change reaches your
branch without you seeing it first. Bifrost decides from the commit it made, with git in the
round's clone, never from what the session says it changed (`CIFixRule`):

- A test is a file inside a `test`, `tests`, `Tests`, `__tests__`, `e2e` or `__fixtures__` folder,
  fixtures included, as long as no source root sits above that folder. The source roots are `src`,
  `source`, `Sources`, `lib`, `app`, `pages`, `routes`, `public`, `static`, `pkg`, `internal` and
  `cmd`, in any case, since a test folder below one of them can be app code, such as a route at
  `app/test/page.tsx` or helpers a library exports from `src/test`. Maven's and Gradle's
  `src/test/java`, `kotlin`, `scala`, `groovy` and `resources` are the one layout below a source
  root that still counts. A file named as a test counts wherever it is, as long as its last
  extension is a language's (`limit.test.ts`, `Button.spec.tsx`, `limit.spec.mjs`, and the same for
  Swift, Python, Go, Rust, Java, Kotlin, Ruby, PHP, C# and so on), so `openapi.spec.yaml` or
  `app.test.json` don't. So does a Swift test named `*Tests.swift` or `*Test.swift` inside a test
  target's folder (`Tests`, or one ending in `Tests` such as `AppTests`).
- A `.yaml`, `.yml`, `.json`, `.jsonc` or `.xml` file in a test folder only counts inside a
  `fixtures`, `__fixtures__` or `testdata` folder there, or in Maven's `src/test/resources`, as
  `k8s/test/deployment.yaml` is what a test environment runs on and not a test.
- Some files never count as tests, wherever they are, because they change how the project builds,
  installs or runs its checks: anything whose name or folder starts with a dot (so all of
  `.github/`), `package.json`, `tsconfig*`, `jsconfig*`, lint and formatter settings
  (`eslint*`, `prettier*`, `biome.json`, `stylelint*`), any `*.config.*` or `*.conf.*` file,
  lockfiles and other dependency files (`pnpm-lock.yaml`, `yarn.lock`, `Package.swift`,
  `Package.resolved`, `go.mod`, `requirements*.txt` and the like), build files (`Makefile`,
  `Dockerfile`), scripts (`.sh`, `.ps1` and so on), settings files (`.ini`, `.cfg`, `.toml`,
  `.properties`, `.env`), Terraform's files (`.tf`, `.tfvars`, `.hcl`) and Xcode's settings and
  test plans (`.xcconfig`, `.pbxproj`, `.xcscheme`, `.xctestplan`, `.plist`). Workflow files were
  already off limits for a fix, and they still are: a fix commit can never hold one, so a fix that
  needs one ends with a question instead.
- A test runner's own files don't count either, since a change to one changes how every test runs:
  `conftest.py`, `pytest.ini`, PHPUnit's `phpunit.xml`, Mocha's `mocha.opts`, Minitest's and RSpec's
  helpers, JUnit's `junit-platform.properties`, the setup and teardown files runners load
  (`setup.ts`, `setupTests.js`, `test-setup.ts`, `global-setup.ts`, `bootstrap.php`, and any name
  with a `.setup.`, `.teardown.` or `.workspace.` part, such as `jest.setup.js`, `auth.setup.ts` or
  `vitest.workspace.ts`), and anything below a `__mocks__` folder, which Jest puts in place of the
  module it mocks.
- Snapshots and images never count, wherever they are: a `.snap` file, anything in a
  `__snapshots__`, `__image_snapshots__` or Playwright `*-snapshots` folder, and images and PDFs by
  their extension. Updating one accepts whatever the app does now, which only you can judge. Any
  other file git calls binary waits too, since no line check can see what it changes, and the card
  names it the way it names a file that isn't a test.
- A test-only fix still waits when it weakens the tests, which Bifrost reads from the lines of the
  patch, file by file. A fix weakens a test file when it deletes, renames or copies it (a test that
  moves can drop out of its runner's pattern), when it only takes lines out of it, or when its code
  lines end up with fewer test declarations or fewer assertions than before. The lines it removes
  count against the lines it adds, so taking a test out counts even when other lines go in, and a
  comment never counts, whether it has a line of its own or comes after code, so commenting a test
  out takes it away, and so does moving an assertion into a comment at the end of a line. Where a
  comment mark could be inside a string, Bifrost reads the line the way that holds the fix. The
  declarations are the test cases and groups of the tools we know (`it(`, `test(`, `describe(` and
  their forms, RSpec's, XCTest's `func test…`, Swift Testing's and JUnit's `@Test`, pytest's
  `def test…` and `class Test…`, Go's `func Test…` and subtests in a Go file, Rust's `#[test]`, C#'s
  attributes), and the assertions are `expect(` and helpers such as `expectEqual(`, `assert` in its
  forms (`assert(`, `assertEqual(`, `assert_eq!(`, a bare `assert`), XCTest's `XCTAssert…`, Swift
  Testing's `#expect(` and `#require(`, C#'s `Assert.`, testify's `require.`, `should`, Go's
  `t.Error` and `t.Fatal`, and `pytest.raises`.
- It also waits when the added code lines hold more skip, focus or known-issue markers than the
  removed ones (`.skip(`, `.only(`, `.todo(`, `.fixme(`, `.fails(`, `.failing(`, `xit(`, `fit(`,
  `pending(`, `self.skipTest(`, `pytest.xfail(`, `pytestmark = pytest.mark.skip`, `@unittest.skip…`,
  Swift Testing's `.disabled(`, `.enabled(if:` and `withKnownIssue`, XCTest's `XCTSkip`, Go's
  `t.Skip(`, JUnit's `@Disabled`, `@Ignore` and assumptions, Rust's `#[ignore]`, ExUnit's
  `@tag :skip`, Playwright's `test.fail(` and the like), when an added comment holds a line of code
  the fix removed, when an added line opens a block comment (`/*` with no `*/` after it,
  `#if false`, a Python `"""` block or Ruby's `=begin`), which can hide whole tests that stay in the
  diff as context, and when an added line leaves the file or part of it out of the build: Go's
  `//go:build` and `// +build`, Rust's `#![cfg(…)]`, `#[cfg(…)]` and `#[cfg_attr(…)]`, a
  preprocessor `#if` in Swift, the C family and C#, and Ruby's `__END__`. A line that already had a
  marker can change without counting.
- It's a check of lines, so some changes that weaken a test go out at once all the same: an import
  that points the test at another module, an added mock (`jest.mock(`, `vi.mock(`,
  `unittest.mock.patch` and the like), an expected value that changed (`toBe(10)` to `toBe(20)`), a
  looser matcher, a setup file with a name Bifrost doesn't know that a runner loads through its
  config, or a test that's still there but no longer runs for some other reason. It also holds a few
  fixes it didn't need to, such as one that adds a JSDoc or docstring block, or `#[cfg(test)]`. Test
  code also still runs in CI with the workflow's secrets, so test-only is about what you need to
  review, not about what can run.
- The session can only make this stricter. A fix result says `changesBehaviour`, true or false,
  and true holds even a test-only fix. A result that leaves it out counts as true, so the fix is
  held rather than lost. Nothing in the result can make Bifrost push a fix the rule holds.
- If git's patch of the fix isn't one Bifrost can read, a test-only fix waits too, since Bifrost
  can't check it. A patch with a byte that isn't UTF-8 is held that way, but its card can't show the
  diff, so Apply stays off with "Bifrost can't show you one of the files in this fix, so 'Apply' is
  disabled. Revise it, or handle the comment yourself." and only Revise and Discard work. A patch
  git can't hand over at all, because it's past git's 16 MiB output limit or git fails, can't be
  held either, since a held change needs its diff. The round then stops without pushing anything and
  asks "Bifrost couldn't commit Huginn's fix, the Event log has the details. Tell Huginn what
  to try next, or fix it yourself.", and the Event log has git's reason, or "The held change is too
  large for Bifrost to read." for a patch past the limit.

**Whether the fix is still needed.** The session can take a while, and CI can pass on a re-run or
the branch can move in the meantime. So once the fix is committed, Bifrost reads the head again and
asks whether one of the jobs the round took still fails (`CIRule.need`):

| GitHub says | What happens to the fix |
| --- | --- |
| One of those jobs still fails, whatever the others do | It goes, or waits, by the rule above |
| The head passed, even with the old failure still listed, or the PR has a newer commit | Nothing is pushed. The fix is kept as a held change that's out of date from the start, with one line in the Event log and no notification |
| CI is running again, only another job fails, a job of the same name failed again in a new attempt, there are no checks, or Bifrost can't read them or gets no answer | It waits as a held change you can still apply, and its card says which of these it was |
| The PR was closed without a merge | Nothing is pushed. The fix is kept as out of date, like after a pass, and it stays as long as the PR's other cards (30 days). When the PR is reopened and still fails, it gets a round as usual, unless a push of the fix had begun (see "A fix that was taken off") |
| The PR was merged or isn't yours any more, or "Fix failed checks automatically" went off and you didn't ask for the round | The fix is dropped, with one line in the Event log. Its commit isn't on GitHub, so Settings lists it under Saved copies, with a second line |

A kept fix counts as one of the chain's two, the same as a pushed one. When only the push finds the
newer commit on the branch, the fix is kept in the same way and joins the chain. CI can still pass
in the moment between that read and the push, since GitHub has no way to make a push depend on a
check.

A held fix is a question of the PR under the fixed item `bifrost-ci-fix`, with the held change as
its ask and its commit under a held ref, so the row says "1 proposal pending" and it has a card
like any other change. Its place is "Failed checks on 4f2a91c", its summary is the session's reason,
and the line under it adds why Bifrost held it to "Changes ready - 1 file, +5 −2.":

| Why | The line |
| --- | --- |
| A file that isn't a test, a snapshot or a binary file | "Pending review - changes src/limit.ts and 2 more files" (or "and 1 more file", or nothing after the path for one file) |
| The session's flag | "Pending review - marked as a behaviour change" |
| A patch Bifrost can't read | "Pending review - Bifrost couldn't read the whole change" |
| A weakened test | "Pending review - removes or skips tests in tests/limit.test.ts" (a renamed test file shows its new path) |
| CI is running again | "Pending review - CI is running again" |
| Only another job fails | "Pending review - a different check is failing now" |
| The same job failed again in a new attempt | "Pending review - the checks ran again while this was being made" |
| Bifrost can't tell | "Pending review - Bifrost couldn't tell whether this is still needed" |
| Fix with Huginn started the round | "Pending review - started with Fix with Huginn" |
| It may have been pushed, and Bifrost couldn't look | "Pending review - Bifrost couldn't tell whether this reached GitHub" |
| It may have been pushed, and it isn't on the branch | "Pending review - this isn't on the branch now, and Bifrost can't tell whether it was removed or never got there" |

When the rule holds a fix and CI doesn't say it's still needed either, the line gives both, as in
"Pending review - marked as a behaviour change, and CI is running again".

A long path shows its last 100 characters after an ellipsis. The round that holds a fix sends one
notification, "Fix ready" with the PR under it. The card's Apply button says "Apply and push", under
the buttons it says "Pushes the fix.", and once it's gone, "Pushed 4f2a91c.", since there's no
thread to reply to or resolve. Apply works as it does for any held change, pushing exactly the patch
the card shows, and it sends no review requests, so it's the same push the round would have made.
The pushed commit joins the chain.

Before it sends anything, Apply reads the head again. A click and an Apply that goes on by itself,
after a quit or once Watch GitHub is back on, treat what they find differently, because your click
may be hours old by then:

| GitHub says | By itself | Your click |
| --- | --- | --- |
| One of the jobs the round took still fails | Goes on, unless its push had already begun (see below) | Goes on |
| The head passed, or the PR has a newer commit | The card goes out of date | The card goes out of date |
| CI is running, fails some other way or has no checks | The fix goes back to its card, with the reason in its line and one line in the Event log | The first click says so and sends nothing, and the next one goes |
| Nothing, because Bifrost can't read the PR, or can't read the branch | Waits and looks again at the next poll. After five polls the fix goes back to its card, so it never holds up the PR's other work | The same as above, but after a pass or a newer commit it fails with the reason |
| The fix is on the branch already | Records it and sends nothing | Records it and sends nothing |

The first click puts what CI does in the card's line, as in "Pending review - changes src/app.ts,
and CI is running again", and under the buttons it says "CI is running again. Apply again to push it
anyway." When the line says it already, one click is enough. Try again on the row works the same
way, with that text as the row's reason. A request round that starts while such an Apply waits puts
the fix back on its card rather than sending it, with the same line in the Event log.

An Apply saves that its push is starting just before it starts. When a quit came after that, Bifrost
looks on the branch first. A fix that isn't there never got there, or it did and somebody took it
off again, and nothing tells those two apart. So it never goes a second time by itself, even with
the same failure still there. It goes back to its card, which says it isn't on the branch now, and
one click on Apply sends it. When Bifrost can't look, the card says it couldn't tell whether the fix
reached GitHub. Either way the fix joins the chain, and Apply looks on the branch before it sends
anything. Those lines are about the push and say nothing about CI, so when CI is unclear by the time
you click, the first click still says so.

The read that decides is the last one before the push, and the push goes by the state, author and
branch in that same read. Saving the outbox and fetching the branch come after it, so CI can still
pass in those few seconds.

A held fix counts as one of the chain's two fixes from the moment it's held, and while it waits no
CI round starts on its head. Once a poll shows the head has moved or passed, even with the old
failure still listed, the card goes out of date with "The checks have changed since this fix was
made, so it might be outdated.", unless an Apply has it at that moment. There's nothing left for a
round to redo then, so the card only offers Discard, and it stops holding up its head: a new failure
there gets a round, and a fix that round holds takes the old card's place. Its line then ends "It
replaces an earlier fix that wasn't used." A fix that reached GitHub after all isn't unused, though.
When the poll's new head is the fix itself, the card goes and the fix is recorded in the chain, and
an open CI question about the old head goes with it, as it does after Apply. When it's another
commit and the fix may have been pushed, Bifrost looks for it on the branch first, under newer
commits or as GitHub's signed commit, and only a fix that isn't there goes out of date. While it
can't look, the card stays as it is until the next poll. The row stops counting the old card as
pending and says "1 unused fix" instead, so a PR that passed can offer Merge.

When the commit of a held CI fix is gone from the clone, because you deleted the clone say, and it
hadn't gone out of date, nothing can push it but CI may well still need it. So Bifrost doesn't call
it unused: the card says "This fix isn't in Bifrost's copy of the repository any more, so it'll make
another one if the checks still fail.", the Event log gets the same, and the next poll that shows
the failure starts a round for it. The lost fix still counts as one of the chain's two. It's found
at a click on Apply, by an Apply that goes on by itself, or when the patch is read.

A lost fix whose push may have begun is different, as somebody may have taken it off the branch on
purpose. Bifrost doesn't make that one again by itself, not even once the failed job has run again.
The card and the Event log say "It may have been taken off the branch on purpose, so Bifrost won't
make another one by itself.", and the row counts a CI question that says the same. An answer there
starts a round with one more fix, as for any CI question, and Dismiss leaves the failure to you. A
new commit on the branch gets rounds as usual.

Revise reads the head first in the same way, and after a pass or a newer commit it keeps the fix,
out of date, and starts nothing. A round only starts on a head that failed, so while CI runs, or
when Bifrost can't read what it says, the fix stays too, its line gets the reason, and the card says
"CI is running again, so your notes weren't sent. Send them again when it's finished." or "Bifrost
couldn't tell whether this is still needed, so your notes weren't sent. Send them again in a
moment." The notes stay in the box. On a failed head it sends a current fix back the way an answer
to the CI card does: the held fix and its ref go, it becomes a CI question about the head it was
made for with your notes as the answer, and one CI round goes into the queue with one more fix
allowed. The round makes the fix again, and the rule checks the new one like any other. The card
says it's reworking for as long as that answer waits. If the head moves before the round takes it,
the answer belongs to the old head and the round only looks at the new one. It doesn't go while the
PR has a question about failed CI on another head, answered or not, so that one's never lost.
Dismiss drops the fix. On an unused one that's all it does, and on a current one whose head is still
in the chain, it also stops the CI rounds on that head, as it does on the CI card. A held fix keeps
the PR's request session from the idle stop until you've dealt with it, just like a comment's held
change (see "PR sessions").

**A fix that was taken off.** Once Bifrost has made a commit to go on top of another one, a fix or a
merge, no round starts by itself on that lower commit again. When the branch is back on it, somebody
probably took it off on purpose. A merge conflict there waits for Resolve conflicts, also when the
base moves, and also after you discarded a merge. Failed CI there, even in a new run, asks "Bifrost
already made a commit to go on top of this one, but it isn't on the branch now. It may have been
taken off on purpose, so Bifrost won't make another one by itself. Say what to try next to start
one, or fix it yourself." An answer starts a round with one more fix, as for any CI question. It
goes by the commits Bifrost keeps for the chain, so a new push of yours that gets a round of its own
starts a new chain and forgets it.

**When a round can't go on.** An automatic round that a lost connection, a time limit or a limit of
GitHub's stopped before its session asks nothing. That goes for reading the PR, making the clone,
the fetch, and the logs when not one of them came. There's a line in the Event log, and the first
poll after 15 minutes (`WorkRule.readRetry`) starts it again. One that you asked for says what
happened, as nothing would start that again.

Each stop that isn't quiet becomes the CI question of the PR, so you can tell Huginn what to try
next. Hitting the limits asks with no new session turn: "Huginn has already made two fixes and
Bifrost has re-run the failed jobs once for this commit, but the checks still fail. Tell Huginn
what to try next, or fix it yourself." A session that ends by itself asks "The session ended partway
through, so Bifrost didn't push anything. Give Huginn a hint and it'll try again, or handle it
yourself." The other stops say what happened in the same flowing way and end in the same offer, such
as "Huginn spent over 30 minutes on the failed checks, so Bifrost stopped it before anything was
pushed." or "GitHub didn't accept Huginn's fix, so the branch may be protected - the Event log
has GitHub's reason." A head that moved or a branch someone rewrote asks nothing, since the new head
is a new chain, and a finished fix is kept (see above). So is a fix that GitHub signs when its
answer never came: it waits on its card until the next poll finds GitHub's own commit of it on the
branch, or doesn't. The Event log says why too, with the line of git or GitHub when there is one,
such as "Bifrost couldn't push Huginn's CI fix to acme/app#12: hook declined".

**The safety net.** Changes in the worktree that no round made stop the round before its turn, and
so does an edit of one of the fix's files just before the commit. Nothing is pushed then. Any other
file that turned up during the turn stays out of the fix, which goes as usual, and stops the next
round. The row shows "Unpushed changes" in amber with the tip "Blocks the fix for failed checks. Ask
Huginn to commit the changes, or discard them." and the buttons Open session and Discard changes.
After Discard, the next poll tries again. An own request of yours goes first, or waits for you after
the round, as in the other rounds (see "Your own requests").

**A restart.** A round that was getting ready goes back to the queue. One whose session was running
waits for it. A round that was posting a fix looks for that fix on the branch first, before anything
else can end it, and either finds the commit Bifrost made or GitHub's signed commit of the same
files, whatever "Sign commits through GitHub" says by then:

| The fix | What the start does |
| --- | --- |
| Is on the branch | Records the push and sends nothing, even if CI has passed, the PR has closed or the setting is off by now |
| Isn't on the branch, and it's still needed or may be | Pushes nothing. The fix waits on a card with "Pending review - this isn't on the branch now, and Bifrost can't tell whether it was removed or never got there", with what CI does after it when that's unclear, and it joins the chain. One click on Apply sends it |
| Isn't on the branch, and it isn't needed or allowed any more | Keeps it as out of date or drops it, like a fix that's just been finished (see "Whether the fix is still needed"). Either way it joins the chain, as it may have been taken off |
| May be there, because Bifrost can't read the PR or fetch the branch | Pushes nothing. The fix waits on a card with "Pending review - Bifrost couldn't tell whether this reached GitHub", and it joins the chain, so a failure on it keeps the budget. When it's the PR that Bifrost can't read, it asks about that as well. Apply on the card looks on the branch first, so it never sends the fix twice |
| Can't be looked for, because the PR isn't open and its branch is gone from GitHub | Keeps it as out of date when the PR was closed, and drops it when it was merged, with one line in the Event log |
| Should wait on a card, but git can't read it just now | Keeps it in the CI question, which says "There's a finished fix for this, but git couldn't read it just now. Bifrost will keep trying, or you can tell it what to try next.", and it joins the chain. The next three polls do the same look again, and once git answers the fix is on its card. If it never does, the question changes to "There's a finished fix for this, but git can't read it, so Bifrost has stopped trying. Say what to try next to start another one, or fix it yourself.", with one line in the Event log, and a new commit gets its rounds as usual. A restart gives it another three polls |

Bifrost can't tell a push that never arrived from a fix that arrived and was then taken off the
branch, as the branch looks the same after both, and the round only saves that it's about to push.
So a quit in the moment between that save and the push also ends on a card, although nothing went.
The start looks through the fix for something private like any other one that goes on a card (see
"The check on what goes out"), but what Huginn reported of its checks is gone with the quit, so
its card says "Huginn's checks Unknown". The same limit works the other way when somebody rebased
the fix onto something else: Bifrost only knows its own commit and GitHub's signed one, so a rebased
copy reads as not on the branch.

A fix that git can't read isn't given up on. It keeps its place through a pass or a new head, so it
still ends up as unused rather than lost, and the retries add no further lines to the Event log. An
answer you give takes over from it, like an answer to any CI question, though not in the moment a
retry runs: the answer isn't taken then and you send it again. Only a commit that git says isn't in
the clone any more ends the round for good, with "Bifrost couldn't push Huginn's fix, the Event
log has the details." and the usual offer. An older Bifrost shows the question and doesn't try again
by itself.

The fix was counted just before its push, so none of these count it again, and the worktree goes
back to the head unless the fix is on the branch. If the setting is off by then and the fix isn't on
the branch, the fix is dropped and nothing starts. It still joins the chain, so once the setting is
back on and the same head still fails, Bifrost asks and starts no round by itself (see "A fix that
was taken off"). A fix whose push never began, as the setting went off just before it, gets a round
again then, with the fix still counted. A round that was posting a re-run never sends it again,
since GitHub may already have started it. It asks "Bifrost can't tell whether GitHub re-ran the
failed jobs, so check the pull request there." instead, and the row doesn't show "Re-running
checks".

`ReviewRounds` runs the rounds, with the poll, the question and the ends in
`BifrostReviews/Services/CI/CIRounds.swift`, and the steps of one round in `CIRound.swift`. The
rules, the stop texts and the logs are in `BifrostReviews/Model/CI`, with the rule that holds a fix
in `CIFixRule` and the held fix itself in `CIHold`. `CIRoundJourneyTests` runs whole rounds with
real git, the fake GitHub and scripted session rows, `CIRoundCutTests` cuts them off at every step
and starts them again, and the tables of the rules are in `CIRoundRuleTests` and `CIRoundEndTests`.

**Trying it by hand.** On a scratch PR of one of your own repositories with "Fix failed checks
automatically" on, make a test fail. The row shows "Fixing checks" and then a fix of the test lands
on the branch. Break the app code instead and the row ends on "1 proposal pending", with a card that
says why Bifrost held the fix, and Apply pushes it. A flaky job shows "Re-running checks" and GitHub
shows one re-run.

## The panel

The Reviews button sits in the side bar after Service status, and it shows a small dot while
something waits for you: a request that flashes, a review to check, or a question from Huginn or a
change of yours that needs you on one of your PRs. It opens the PR Workspace, which is the review
window (`review-window.md`), or brings it to the front. With Open Reviews in PR Workspace off in
Settings it opens the Reviews panel instead, and it also does while Watch GitHub is off, as the
panel is what says how to turn that on. A right-click on the button offers the other one, Open as
panel or Open in PR Workspace.

The Reviews panel has four tabs, For review, My PRs, Reviewed and Closed, each with its count. The
For review count turns red while a row flashes, and the My PRs count while a row of yours needs you,
with proposals or questions pending or your own change waiting. Reviewed and Closed stay quiet:
their counts never turn red and their rows never flash. To the right of the tabs, "Updated 09:07"
says when the last good poll was (with the day too once that's another day), and Refresh polls
straight away. Its icon turns, once a second and with no end, from your click until the poll that
the click asked for ends, also when that poll fails. A click during a poll of the timer asks for one
more poll, so the icon turns until that one ends. A poll of the timer and the first poll never turn
it, and with Reduce Motion on it stays still (`ReviewsWatcher.refreshing`). The button after it
opens the PR Workspace at the pull request you left last, and its tip has the shortcut.

When the panel is too narrow for all of that, as in the 300-unit right column of the Fixed layout,
the bar gives way one step at a time. "Updated" drops to just the time, then the time goes and
Refresh's tip says it instead ("Refresh. Updated 09:07."), then the tabs close up their padding, and
last the tabs scroll sideways, with the two buttons staying where they are and the open tab scrolled
into view. While the bar still shows the time, Refresh's tip is just "Refresh".

The rows give way too. While both ends of a row's second line fit in full they share it, and when
they don't, the status and the buttons move to a third line of their own, at the right. Nothing on
the row is dropped for it: the long texts shorten so the short ones stay whole, and on the third
line only the text shortens, never a button. The row picks its height by the room it keeps and not
by what it says at that moment. A For review row keeps room for "Requesting changes…", a My PRs row
for "Resolving conflicts", and every row for the longest age, so none of them changes its height
while a review goes out, while Huginn works, or as the age counts up (`ReviewRowView.lineTwo`).

What the panel shows below the tabs depends on where Reviews is:

| State | Panel |
| --- | --- |
| Watch GitHub is off | "Watch GitHub is off. Turn it on in Settings to see your pull requests." and an Open Settings button, with no tabs |
| On, with no answer yet | "Checking GitHub…", with no tabs |
| On, but Bifrost can't find Claude Code | "Reviews needs Claude Code, and Bifrost can't find it. Install it, then open Bifrost again.", with no tabs; Reviews doesn't start until Bifrost finds it, at the next start or with Try again under Live details in Settings |
| The store didn't open | The store's own line, such as "Reviews is running in another copy of Bifrost.", with no tabs; this copy does nothing on GitHub. While another copy has the store, this one looks again at the pace of the polls, and at a Refresh, and starts once the other has quit |
| gh is missing or logged out before the first good poll | The friendly gh line in place of the rows |
| Any other failure of the first poll | Only the gh line, at the bottom |
| Either of those, on a tab with something that's on this Mac | The rows of Reviewed or Closed, or on For review a line for each PR you wrote something for, with the gh line at the bottom |
| A good answer | The rows of the open tab, or when it has none, "No pull requests" on For review and My PRs, "No reviewed pull requests" on Reviewed and "No closed pull requests" on Closed |

When a later poll fails, the rows of the last good poll stay where they are and the gh line sits at
the bottom of the panel until a poll works again. The marks of the checks on My PRs are dimmed until
then and the loader keeps still, and the tip of each says from when it is and for which commit.

An answer with an error, or with something Bifrost can't read, has "Some pull requests couldn't be
read." in the same place on every tab until a whole answer comes. When GitHub has more than the 50
PRs that a search gives, For review says "Showing only 50 of the review requests." and My PRs
"Showing only 50 of your pull requests." (`PollAnswer.Gaps`).

While a repository needs trust, the Requires trust strip sits under the tabs (see "Clones and
trust").

On Reviewed and Closed, while the tab has rows, a strip under the tabs says "Kept until you clear
them." with a Clear all button. Clear all asks first in Bifrost's own dialog, with the count of
the tab's rows, folded groups included, since there's no undo: "Clear 7 pull requests?" (or "Clear
1 pull request?"), with "Each one returns only after another review." on Reviewed or "This can't be
undone." on Closed, and the button Clear all. Only the rows it counted go, so a PR that a poll adds
while the dialog is open stays. To clear one row, click the × at the end of its first line, which
shows while the pointer is on the row and has the tip "Clear from Bifrost.", or choose Clear in its
row menu. A click on the × only ever clears, Cmd+click included, and clearing changes nothing on
GitHub.

On Reviewed each group has a header with its name and count, such as "Changes requested · 2", and
a chevron. A click on the header folds the group or opens it again, and a folded group still
counts in the tab. Bifrost remembers the folds in ui-state.json, so a restart keeps Approved
folded (`docs/behaviour/stores.md`).

Each row has the two lines described in "The rows". A new request flashes, unless a failed check
stops a review (see "For review"): a red layer behind the row fades from full to a quarter and back
once a second, and turning Row flash off in Settings
stops it (the tab count stays red). The red box before the text of a My PRs row that needs you
flashes the same way. With Reduce Motion on, the red layer and the box show without flashing. The
buttons on the right depend on the row: Approve in soft green where Huginn suggests approval (see
"Approve"), Comment in amber or Request changes in red where Huginn suggests that instead (see
"Opening a review"), Review on a request that waits for you (a new request, one you've already seen,
a team request, or one Huginn found nothing to flag on and that has no Approve), Try again on a
failed review where that can help (Review where something has to change first), Snooze on a new
request, and Remove on a row that others approved, which hides it in Bifrost and changes nothing on
GitHub. A PR that a failed check stops gets no Review button. On a My PRs row where proposals or
questions are pending, Review in soft green opens that PR's proposals and questions instead, a row
whose resolved merge waits has Push merge (see "Pushing a resolved merge"), and a My PRs row that
GitHub says can merge now has Merge in soft green in place of Waiting (see "Merging"). While a round
runs or waits in the queue, the row shows that state with no Review button, but Review stays in the
menu and a click on the row still opens them.

- A click on a My PRs row where proposals or questions are pending opens the PR Workspace at the
  first of them (`docs/behaviour/review-window.md`, "Opening it from a row"). A click on any other
  row opens the chat of its PR session while that session is working or needs you, and otherwise
  does nothing. It acts a moment after the click, once it's clear that no second one is coming.
- A double-click on a row opens its PR in the PR Workspace.
- Cmd+click on a row, or a click on its PR number, opens the PR on GitHub, and only ever its https
  address on github.com.
- A right-click or a Control-click shows the Bifrost menu with only the items that apply to the row.
  On a For review row they come in this order: Open in PR Workspace, which opens the PR in the PR
  Workspace; Open on GitHub; Open session while the PR has a session that isn't parked; Approve
  while the row offers it, CI isn't running and nothing is being written to the PR; Comment or
  Request changes while Huginn suggests it and nothing is being written to the PR; View findings
  while the row has another result to show, such as an approval with a note or findings, and nothing
  is being written to the PR; View your text while the row offers no review and there's text you
  typed on an earlier one; Review or Review changes (Try again on a failed row where that can help)
  whenever a round can start, with Full re-review once there's been a review; Remove on a row that
  others approved; Cancel review while a review waits in the queue or for trust; Stop session;
  Snooze on a new request that can flash (not while a failed check stops a review); and Unsnooze on
  a snoozed row. On a My PRs row: Open in PR Workspace; Open on GitHub; Open session; Review while
  proposals or questions are pending, also while a round runs or waits; Address comments and Address
  Copilot comments while their items wait and Huginn is waiting, needs you or failed, and Address
  comments also after a failure that Try again can't help; Resolve conflicts while the PR has
  conflicts that a round can resolve (no round, no queued round, no unsent updates), or Push merge
  and Discard merge while a resolved merge waits; Try again after a failed round where it can help;
  Don't send the rest while the writes of a stopped round wait for Try again; Cancel while a round
  waits in the queue; and Stop session while a round runs. A PR from a fork has Open in PR Workspace
  and Open on GitHub only. On a Reviewed or Closed row: Open in PR Workspace; Open on GitHub; Open
  session, as on For review; View your text, as on For review; and Clear. While the menu is open it
  follows the row, and it closes if the row goes. While something about the PR went wrong and hasn't
  worked since, Show in Event log comes after Open on GitHub on any row, and opens the log at it.
  Only Approve and Push merge write to GitHub, and only because you chose them: a review round
  writes nothing, Comment, Request changes, View findings and View your text just open the review
  window, Don't send the rest sends nothing, Clear only changes what Bifrost keeps, and a request
  round's result is checked before Bifrost posts anything.
- The rows never take the keyboard focus, and neither does the panel.

The ages on line 2 and "Snoozed 42m" are worked out when the rows are built, so the panel keeps them
current with a display clock of its own: every 30 seconds while the panel is in a frame, it asks the
watcher to build the rows again at the current time (`ReviewsWatcher.refreshTimes`), which costs no
call to GitHub.

Until you turn on "Address comments on my PRs automatically" in this app and confirm it, the My PRs
tab shows "New review comments can be addressed automatically." with an Open Settings button above
the rows. While a resolved merge waits and you haven't said yet whether Bifrost goes on pushing
those by itself, the tab asks that above the rows as well (see "Pushing a resolved merge").

A click on a Reviews notification opens the PR Workspace at the pull request it's about, or at the
one you left when it's about several. With Open Reviews in PR Workspace off it shows the main window
with the panel instead, apart from "Comments require attention" and a CI fix that waits for you,
which always go to the PR Workspace as you can only answer or apply them there. With Watch GitHub
off by then every one of them shows the panel. "Requires trust" always does, as a folder is only
trusted there. "Comments require attention" goes to the first thing Huginn has for you.
Notifications only show while the main window doesn't have the focus, as with the box
alerts, and one that macOS refuses leaves a line in the Event log.

### Approve

Approve is the quick way to agree with Huginn. It shows on a For review row where Huginn suggests
approving the commit you'd be approving: a row that suggests Approve, a Review ready row with an old
Approve draft on GitHub, or a row where you deleted a draft with Approve instead in an older
Bifrost. It doesn't show while a pending review on GitHub would stop it, or once your latest opinion
on GitHub already approves the head commit, and a PR with failing CI gets none. While CI is running
the button is there but greyed out, with the tip "The checks are still running. Approve when they've
passed.", and it stays out of the row menu. The same goes for a commit with no CI results, for a
result Bifrost can't read, and while GitHub still works out its test merge, each with its own tip
from the table below.

An approval needs a fresh, explicit pass for the exact commit. The row goes by the last poll, which
may be a few minutes old, so a click reads CI again together with the rest of the PR, and only
GitHub's own word that the head commit passed counts. It counts as still running while any check in
the list is, even when GitHub already gives a pass. The list has at most 100 checks, so with more of
them only GitHub's word speaks for the rest. When GitHub's test merge has a result of its own, that
has to be a pass too (see "The GitHub data").

GitHub's pass only covers the checks that are there. A job that waits for another one isn't there
until that one ends, and a required check nobody has reported isn't there at all. So the same read
also asks whether GitHub Actions has finished its work on the commit, and which checks the base
branch requires, by its branch protection and its rulesets. It doesn't look at a ruleset that asks
for a whole workflow or a deployment. While Actions is busy, CI is still running, and while a
required check is missing, the reason names it. Another app can open a check suite on every commit
and never use it, so an unfinished one of another app doesn't hold an approval back. If the answer
doesn't say, Bifrost can't tell and doesn't approve. That goes for a PR in one of GitHub's stacks
too, when the stack is for another branch than the PR itself, because the rules that count are then
those of a branch this read doesn't have. Only an approval asks for all this, so an account that may
not read it can still comment and request changes.

An approval also needs a review that surely was of every change. The saved result says which branch
it was compared with and every merge base of that moment, and an approval only goes with exactly
one merge base, for the branch the PR has in that last read. With more than one, the diff Huginn
saw starts at just the first and can miss a change. If somebody pointed the PR at another branch,
its changes may be others. A result from Bifrost 1.7 or older has none of this, and nor does one
whose file was damaged. In all of these, nothing approves from the row, and the error
line says so, with Open on GitHub. Bifrost doesn't ask whether you want to go on, because saying
yes to a question isn't the same as looking at the new comparison: a new review is the way on, or
GitHub itself when the branch really has several merge bases. New commits on the same branch are no
change, but a branch that was renamed looks the same as another one. Comment and Request changes
still go, as they don't let anything merge.

What's read can still change until GitHub has the approval. That's the time to save the record and
to start `gh` once more, about a second as a rule, and never more than the 30 seconds `gh` gets.
GitHub holds the approval to the commit, but it takes no branch, so a target that changes in just
that moment isn't noticed.

No results, a result Bifrost can't read and a
result for an older commit are never taken for a pass. That also means Bifrost can't approve a PR in
a repository without CI for now, so it says so and links to the PR on GitHub, where you can. An
approval that was stopped isn't kept for later, so it never goes out by itself once CI passes or
after a restart; it takes another click.

What a click does depends on what Huginn found, because Bifrost never posts anything you haven't
seen first:

| Huginn found | Approve | Tip |
| --- | --- | --- |
| Nothing | Approves straight away, with no text | "Approve this pull request on GitHub." |
| Only nits | Approves straight away, with no text, so the nits aren't posted; View findings in the row menu shows them | "Approve this pull request on GitHub without posting nits." |
| Only nits, and in an older Bifrost you ticked one or typed a summary that hasn't gone yet | Opens the review window at the findings, and writes nothing, as a plain approval would leave that out | The same |
| Nothing or only nits, and there's something in your draft that you haven't submitted | Opens the review window at your draft, and writes nothing, as the approval would leave it out | The same |
| Anything above a nit | Opens the review window at the findings, and writes nothing | "Check Huginn's findings before you approve." |
| Nothing or only nits, and a summary for the author | Opens the review window at the summary, and writes nothing | "Check Huginn's summary before you approve." |
| An old Approve draft on GitHub | Opens the PR on GitHub, and writes nothing | "Check your pending review on GitHub." |

An old Approve draft is a pending review with only a summary that a round of an older Bifrost left
before Huginn listed its findings. Approve never submits it: you finish it or delete it on GitHub. A
row where you deleted Huginn's draft in an older Bifrost approves straight away, as a row with
nothing found does.

Bifrost only approves when you click: the button (or the menu item) makes the click, and nothing
else in the app can. Before it writes anything, Bifrost reads the PR from GitHub again and checks
that it's still the PR Huginn reviewed. The write then goes only to the PR whose address GitHub gave
back and only on the commit Huginn reviewed, and it approves that commit with no text. An approval
with a summary or comments goes from the review window.

The row shows how the approval is going, so a click never looks stuck. As soon as you click, the
button gives way to a spinning loader and "Approving…", so there's nothing to click a second time,
and Approve leaves the row menu. The state text, such as "Suggests: Approve", goes too, because it
no longer fits once you've clicked; it comes back only if the approval fails. With Reduce Motion on
in System Settings, the loader stays still. Once GitHub confirms the approval, a soft green check
and "Approved" take its place for 3 seconds. Bifrost polls straight away, and GitHub usually drops
the review request once you've approved, which would make the row vanish at once. Bifrost keeps the
row in place until the 3 seconds are up, and then it goes, or moves to You approved if GitHub still
lists the request. GitHub can take a moment to list a new review, so Bifrost remembers the approval
that GitHub confirmed, and the row says You approved until a poll shows the review too (or until you
start a new review round on the PR): it never goes back to offering Approve. Once the row goes, the
PR is already under Approved in Reviewed, even if GitHub's reviewed search hasn't listed the
approval yet (see "The watcher"). If the approval doesn't go through, the Approve button comes back
at once and the reason shows at the bottom of the panel.

The progress never pushes the rest of the row around, because the space for the state text and the
buttons is always as wide as the wider of the two: what the row shows before you click, or the
widest progress, "Requesting changes…". A short state text just leaves a little room before it.

When Bifrost doesn't approve, a line at the bottom of the Reviews panel has the pull request and the
reason. Each one has a line of its own, and it stays there until you close it or approve again, also
when you've closed the panel or clicked on another row meanwhile (`RefusedApprovals`). The Event log
has the reason too. These are the reasons:

| Why | Text |
| --- | --- |
| The PR closed or merged | "This pull request is closed or merged, so Bifrost didn't approve it." |
| It's your own PR | "You can't approve your own pull request." |
| Huginn's suggestion changed, or a round runs or waits | "Huginn doesn't suggest Approve for this pull request any more, so Bifrost didn't approve it." |
| New commits since the review | "This pull request changed after Huginn's review, so Bifrost didn't approve it. It needs a new review." |
| `gh` is signed in to another account than the last poll was for | "The GitHub CLI is signed in to another account now, so Bifrost sent nothing. Click Refresh, then try again." |
| CI failing, or still running | "Checks failed on this pull request, so Bifrost didn't approve it." or "The checks are still running. Approve when they've passed." |
| The commit has no CI results | "This commit has no check results, and Bifrost only approves when the checks have passed. If the repository has no checks, approve on GitHub." |
| GitHub's CI result is for another commit | "The checks haven't reported on the latest commit yet. Approve when they've passed." |
| GitHub is still working out the test merge | "GitHub is still working out whether this pull request can be merged, and there may be checks on the result. Try again in a moment." |
| A required check hasn't reported | "The checks have passed so far, but the required check deploy hasn't reported yet. Approve when it has passed.", or "The checks have passed so far, but 2 required checks haven't reported yet. Approve when they have passed." |
| Bifrost can't read the CI result | "Bifrost can't read the checks of this commit, so it can't approve it. Try again, or approve on GitHub." |
| The review has no merge base or more than one, or was for another branch | "This review may not cover every change for the pull request's current target branch, so Bifrost can't approve it. Start a new review, or approve on GitHub." |
| You've already approved the head | "You already approved this commit on GitHub." |
| You have a pending review on GitHub | "You have a pending review on GitHub. Submit or delete it before submitting this one." |
| A review you sent may have reached GitHub, and nothing has settled it yet | "Bifrost can't tell whether GitHub saved your review, so click Refresh to check." |
| The same, but GitHub has a new review of yours that isn't what you sent | "GitHub has a new review of yours that isn't the same as the one you sent, so Bifrost can't tell whether yours went. Look on GitHub, then say whether it's there." |
| GitHub refused it | "GitHub didn't accept the approval. The Event log has the details." |
| GitHub may have saved it | "Bifrost couldn't tell if GitHub saved your approval. Click Refresh to check." |

The reasons about CI, a pending review, a review that may not cover every change and one that isn't
the same have an **Open on GitHub** link next to them, as the next step can be there.

An approval that GitHub may have saved is never sent again by itself: Bifrost polls, and a second
click reads the PR again first, so it can't approve twice. The same goes for a review that GitHub
may have saved: until a read of your own reviews settles it, Approve, Comment and Request changes
are greyed out on the row and gone from its menu, and the tip of Approve says why. When no read can
settle it, the buttons work again, and Approve sends nothing and says so with the link to GitHub. A
click that still reaches a flow by another path sends nothing, says the same and asks for a poll
instead. GitHub's own words for a refusal go to the Event log with any token hidden.

`ApproveFlow` runs the click, `ApproveGuard` holds the checks and the write, and
`DraftQueries.fresh` is the read, with `PendingChecks` for what's still to come. `ReviewWrites`
keeps the progress that the row shows (`ReviewWriteProgress`, drawn by `WriteProgressLabel`) and the
approvals GitHub confirmed. While an approval has a progress, the watcher keeps its row when a poll
drops the PR (`ReviewRows.holding`), and `ReviewRowActions` keeps the width of the row's state text
and buttons. `ToReviewRules.approveCheck`
decides what Approve opens first, and `ReviewsPanelModel.approve` follows it. `ApproveFlowTests`,
`ApproveGuardTests`, `ToReviewRulesTests` and `ReviewsPanelTests` cover them.

### Merging

When nothing's going on with one of your PRs and GitHub says it can be merged right now, its My
PRs row shows the button Merge… in soft green where it would otherwise say Waiting. Right now means
GitHub's merge state (`mergeStateStatus`) is clean, so the PR is approved under the branch rules,
its required checks have passed and it has no conflicts, and the PR isn't a draft. Anything short of
that keeps Waiting: a PR that's behind its base, blocked by a review or a check the rules still
need, unstable, dirty, not worked out yet, or clean with pre-receive hooks on GitHub Enterprise
Server. Every other Huginn state wins over the button as well, so a row that's fixing, queued,
waiting for you, failed, retrying CI, from a fork or in conflict shows that state instead.

The button also stays away while Bifrost itself has writes on the PR in flight, even with no round
running: an Apply of your proposals, or an own request from the PR's session, whose push and
replies wait in an outbox until they've gone. Merging in the middle of those would leave Bifrost
pushing to a branch that's already merged.

A click merges nothing yet. It opens the PR in the PR Workspace with the merge sheet over it, also
when Open Reviews in PR Workspace is off, as the row's other buttons do. The sheet is the one place
that knows which methods the repository and the rules of the target branch leave, so the row can't
offer one that isn't allowed, and it's also where you edit the commit
(`docs/behaviour/review-window.md`, "Merging"). The trial build doesn't merge, so there the button
only opens the PR.

The sheet starts with the method GitHub's own button would use for you, your last used method or the
repository's default (`viewerDefaultMergeMethod`), and only its own button merges. Under the
question it says when checks began before the PR got its target (see "The GitHub data"). The base
name loses any hidden character, so a branch named to look like `main` can't pass for it. A poll can
land while the sheet is open, so after the click Bifrost checks the row still offers the same merge:
the same head into the same base, with the method still allowed.

The poll behind the row can be minutes old, so Bifrost then reads the PR from GitHub once more, as
Approve does (`MergeQueries`, the read `mergeCheck`), and only merges when GitHub still says it's
open, not a draft and clean, on the head and base the sheet named, with the method still allowed and
no merge queue on the base. With a queue, or when GitHub doesn't say whether there's one, nothing is
sent either, and the sheet says to merge it on GitHub. That matters most when you can bypass the
branch rules, where GitHub would merge a PR that a reviewer blocked a minute ago. It also checks
that nothing of Bifrost's own has started on the PR meanwhile, including a round's last steps after
the round itself has cleared. If any of that fails, nothing is sent, the sheet says why and the
Event log has a line with it.

The merge itself is one write, `mergePR` (GitHub's `mergePullRequest`), with the method you chose,
GitHub's default commit message or your own words from the sheet, and the head commit the row showed
as the expected head, so GitHub refuses it if anyone pushed since. Bifrost never deletes the branch,
though GitHub does if the repository is set up to. While the merge runs the row's button is greyed
out, and whatever happens Bifrost polls straight after, so a merged PR leaves the list as any closed
PR does. After a merge that GitHub took, or might have taken, it stays greyed out until a poll that
started after it has answered, so a second click can't send a second merge before the row goes. A
merge that went leaves "Reviews: Merged owner/repo#12 into main." in the Event log. If GitHub
refuses, the sheet gives GitHub's own reason in the usual way, such as "GitHub refused the request:
Head branch was modified. Review and try the merge again.", and a merge whose outcome Bifrost can't
tell is never sent again by itself. Either one leaves a record in the Event log, and so does a fresh
read that failed. The one Bifrost can't be sure of says "Bifrost can't tell whether GitHub has the
merge of owner/repo#12.", as it may well have gone. Each good poll after it reads that PR once more,
and if it's merged, the record closes and the Event log has "Reviews: owner/repo#12 is merged into
main." That line doesn't say who did it, as somebody else can have merged it meanwhile, and the
branch is the one GitHub names now, also when the PR was pointed at another one in between. Only
when half a minute has passed without a merge does it count as not merged.

`MergeRule` decides when the button shows and whether the fresh read still allows the write, and
`MergeTexts` holds the texts of a merge that didn't go. `MyPRRules.claude` gives the row its
`readyToMerge` state, `ReviewsPanelModel.merge` opens the sheet, `MergeModel` asks and checks,
`MergeFlow` reads and sends, and `ReviewRounds.isBusy` says whether Bifrost works on the PR.
`MyPRRulesTests`, `MergeRuleTests`, `MergeFlowTests`, `GitHubWriteTests`, `PollAnswerTests`,
`ProposalStopTests.aPRWithWorkOnItIsBusy`, `MergeModelTests` and
`ReviewsPanelTests.theMergeButtonOpensTheSheet` cover them.

### Updating a branch

The button and its sheet are in the review window (`review-window.md`, "Updating the branch").
What's here is everything below them (`BranchFlow`).

GitHub updates the branch itself, by merging the newest commit of the target into it. So the merge,
the permissions and any signature are GitHub's, nobody's commits are replaced, and Bifrost needs no
clone for it. It only ever goes after your click, and it never rebases. An update that GitHub
refused leaves a record in the Event log, and so does one that Bifrost can't be sure of, in those
words. The same goes for "Ready for review" and for an edit or a delete of your own comment
(`OwnChanges`).

It's offered on your own open PR when GitHub says the branch can be updated
(`viewerCanUpdateBranch`), and the target can be the branch of another PR. When GitHub's merge state
is `BEHIND`, the PR can't merge without it. Otherwise there's a reason:

| Why not | Because |
| --- | --- |
| The PR is closed, or somebody else's | There's nothing of yours to update |
| It has conflicts | GitHub can't merge it by itself, so that's for Resolve conflicts |
| The target has a merge queue | The queue tests your PR with the newest target anyway |
| It's in one of GitHub's stacks | A stack needs a straight history, and a merge could stop it from merging |
| GitHub says it can't be updated | The branch is up to date, or you may not. GitHub doesn't say which, unless it also says that the branch is behind: then it's you who can't |
| GitHub is still checking for conflicts | It isn't known yet, and that's no yes |
| Bifrost works on the PR itself | Its push or its reply would meet a branch that's just changed |

An update can cost approvals. Where the repository dismisses stale ones, GitHub does that when a
push changes the PR's diff, and its documentation names Update branch as one way that happens.
Bifrost can't tell beforehand, so it knows who has approved and says that an update may dismiss
approvals. The checks run again as well.

After the click the PR is read once more. If somebody pushed, the target changed, or somebody
approved who wasn't named, nothing goes and you see why. The write then has the commit that was on
the screen, so GitHub refuses it if somebody pushes in the last moment. That only protects your own
branch: the target can move on at any time, so what comes in is the newest of it and not
necessarily the list you saw. The two commits before and after are kept in the result, so the
comparison between them shows what did come in.

What happened is read from the branch and never taken from GitHub's answer, as an update can land a
moment later:

| The branch | What it means |
| --- | --- |
| Has a merge on top of the old commit, with a second parent that isn't a commit of the PR | It's updated, also when somebody has pushed on top since |
| Is the same, and GitHub refused | It wasn't updated, with GitHub's reason |
| Has something else on top, and GitHub refused | Somebody pushed first, and it wasn't updated |
| Is the same, with a yes or no answer at all | Not confirmed. Each poll looks again, and after half a minute without a change you can try again |
| Has something else on top, with a yes or no answer at all, or the PR has another target by now | The branch has changed, and Bifrost can't tell whether the update is in it |

One in doubt is never sent again by itself, and a click in that time only looks as well. It isn't
known whether GitHub checks the commit it expects when it takes the call or when it merges, so two
calls close together might make two merges. An update and a merge of the same PR never go together
either: neither starts while the other one goes or may still land, and each says so. After an update
whose answer got lost that lasts until a poll has settled it, so Refresh is the quick way. Nothing
of this is saved. After a restart the read that comes before every write finds the first one if it
worked.

`BranchNow` decides when it's offered and what stops it, `UpdateHold` and `UpdateResult` hold the
texts, `BranchQueries` reads, and `BranchFlow` sends and looks. `BranchFlowTests`,
`UpdateModelTests` and `GitHubWriteTests` cover them.

### Re-running failed checks

Re-run failed is in Checks of the review window (`review-window.md`, "Checks"), and what's here is
everything below it (`RerunFlow`). It's for any pull request with a failed job of GitHub Actions, as
GitHub decides who may do it, and it never goes without your click. It has nothing to do with the
one re-run that a CI round may ask for, so it doesn't use that up.

After the click the head is read once more. When there's another commit, or one of the failed jobs
on the screen isn't failed any more, nothing goes and you see that the checks have changed. Nothing
goes either while Bifrost works on the pull request itself. Then it's one workflow after the other:
its run is read, and one write starts the failed jobs of it again, with the jobs that depend on
them. There's a second between two writes, as for any others.

Each workflow has a result of its own:

| What happened | What it says |
| --- | --- |
| GitHub took it | Started |
| GitHub refused it, or the run couldn't be read | Not started, with the reason. The next workflow still goes |
| Another job of the run still goes | Not started, as GitHub only starts a run again once it's done |
| No answer, and the run hasn't started again | Checking, and the workflows after it aren't started |

One in doubt is never sent again by itself, and a click in that time only looks as well. A run
counts how often it has gone (`run_attempt`), so that number or a run that goes again shows that it
did start. Each poll looks, and after half a minute without it the workflow is "Not started" and you
can press again, also when GitHub can't say anything about the run by then. Nothing of this is
saved. After a restart the read before the write finds a run that has started, and GitHub never
starts one twice at the same time.

`RerunFlowTests` and `RerunModelTests` cover it.

### Small changes of your own

Three buttons of the review window change what's on GitHub already: Ready for review on your draft
PR, and Edit and Delete on a comment you've sent (`review-window.md`, "A draft pull request" and
"Changing what you've sent"). `OwnChanges` does all three. Bifrost Inside doesn't
offer them, so nothing is read for them there, and its filter refuses each one. The trial build
does, for its one PR (`shell.md`, "The trial build").

What the buttons need comes from two reads of their own (`OwnQueries`), and only when there's
something to change: the draft, with who's asked to review it, and your comments in the open PR,
with whether you may edit or delete them (`viewerCanUpdate`, `viewerCanDelete`). No query that
loads a PR has these fields, so an error there costs a button and never the PR.

Each click is one fresh read, one write and GitHub's answer:

- What GitHub has must be what was on the screen, or nothing goes and you see what it has now. A PR
  that's closed, or a comment you may not change, stops it too. If GitHub has it the way you want
  already, it's done without a write.
- Ready for review carries the names that were in its sheet. If other people are asked by then,
  nothing goes and you see the new names, so it never asks somebody you hadn't seen.
- A clear no from GitHub is shown, and you can click again.
- When the answer got lost, or says something else than it should, it's in doubt. Bifrost never
  sends it again by itself: it looks, then and after each good poll, until GitHub has it or half a
  minute has passed without it. Until then the button only looks as well. After that you see that it
  didn't get there, and the next click is a new one.
- What's in doubt is only in memory. After a restart the read before the next write finds the first
  one, so nothing goes twice.

GitHub takes no "only if it still says this" for a comment. So if somebody else edits yours in the
moment between the read and the write, your text wins, and GitHub keeps theirs in the comment's
history. A delete in that moment takes theirs with it.

`OwnChange` has the texts, and `SentComments`, `ReadyForReview` and `ReadyModel` are what the window
knows. `OwnChangesTests`, `SentCommentsTests`, `ReadyModelTests` and `GitHubWriteTests` cover them.

### Opening a review

What Huginn found is in the review window (`docs/behaviour/review-window.md`), and that's where
you write a review and send it. The Reviews panel only takes you there. Nothing on this list writes
to GitHub:

| What you click | What opens |
| --- | --- |
| A double-click on a row, or Open in PR Workspace in its menu | The review window on that PR |
| Comment or Request changes on a row, or Approve when Huginn found something above a nit | The review window on that PR, at the findings |
| View findings in the row menu | The same |
| Comment, Request changes or Approve on a row whose review is a pending one on GitHub, left there by an older Bifrost | The PR on GitHub, where you finish that review or delete it |
| View your text in the row menu | The review window on that PR, with your draft or your notes open |
| The line at the end of For review for a PR that isn't listed any more | The review window on what you wrote (see [One that left your lists](review-window.md#one-that-left-your-lists)) |

View your text is there while a row offers no review and there's something of yours in Bifrost: a
draft, new words for a comment you've sent, a private note, or a text that an older build kept. A
row that does offer the review leads to the same place, so it doesn't have it.

A PR that has no row in any tab, as after a merge or when its repository was renamed, gets the quiet
line, "Unsent review of *owner/repo#12*, no longer listed", or "Your notes on *owner/repo#12*, no
longer listed" when notes are all there is. It goes once you've deleted the text. When the first
poll fails, every PR with a text of yours has that line, without the "no longer listed".

Bifrost 1.7 kept Huginn's result only in `state.json`. `ReviewsStore.review` adds that one to
what's saved of the PR, so the window shows its reason, its note and its findings word for word, and
the first thing you do with it saves it in the PR's own file. What you ticked and typed in the panel
that 1.7 had for it was never saved, so there's nothing of that to bring over.

`ReviewsPanelModel` decides what a click opens and `ReviewWindow.show(_:at:)` opens it.
`ReviewsPanelTests`, `ReviewOpenTests`, `ReviewsPartsTests.approveOnAFindingsRowOpensTheReview` and
`ShellTests.aRowOpensTheReviewWindow` cover it.

### Huginn's proposals

When a request round has something for you on one of your PRs (a held change, a ticket edit, a held
reply, a choice or a question), the My PRs row says how many proposals and questions are pending.
Review on the row or in its menu, a click on the row and the notification "Comments require
attention" open them in the PR Workspace, whatever you've set the Reviews button to open. Each one
is a card there. How they look and what you can click is in `docs/behaviour/review-window.md`
("Answering Huginn", "A reply that's ready", "A ticket edit" and "A fix"), and this section has
the rules they share.

The card of the question about failed CI comes first, then one card for each comment, oldest first.
A card has the place, which is the file and line or the ticket and its field, followed by the
comment's author (Copilot's login shows as "Copilot"), and View on GitHub, which only ever opens the
comment's https address on github.com. Then there's the summary of what the reviewer wants and a
line about it: "Changes ready - 1 file, +5 −2." and the session's reason for a held change,
"Suggestion:" and the session's suggestion for a ticket edit, the session's own line for a reply or
a choice, or for a question why it needs you, which is "This comment is off-limits for an auto-fix,
you'll need to take over." or "This would change a ticket unrelated to this PR, you'll need to
handle this." A held change also has "Huginn's checks" with how they went (see "What Huginn says of
its checks"). Everything from the session or from GitHub that isn't what gets posted shows as plain
text.

A ticket edit shows the field's new text with the words it puts in marked and the words it takes out
struck through (`TextDiff`). A field of more than 2,000 words a side shows its new text plain.

**A change you can't see can't be applied.** A held change's Apply only goes once its patch has been
read and Bifrost can show it, however large it is (`HeldPatch.canShow`). One with a byte that isn't
UTF-8 can't be shown, as you'd see something other than the file, and neither can one that isn't a
git diff. Its card says "Bifrost can't show you one of the files in this fix, so 'Apply' is
disabled. Revise it, or handle the comment yourself." One past git's 16 MiB output limit says "This
change is too large for Bifrost to read, so it can't be applied from here.", and one that git failed
to hand over says "Bifrost couldn't read this change just now, so it's trying again." and is read
again every few seconds while its page is open. The patch of each new held change is read from the
PR's clone as it comes. A held commit that's gone from the clone sends its card out of date, as
Apply would.

**Resolved on GitHub.** The quiet proposals and questions (see "Finished on GitHub") are out of the
way in a folded line, and only offer Bring back and Clear. Bring back, which only a proposal that
Apply can still take has, makes it count again, and its own Apply then sends it although the
conversation is resolved. Clear is what Discard and Dismiss do. A ticket edit says "This ticket edit
hasn't been made.", and one you'd already answered says "You asked for a change before this was
resolved." with your words. One that may have been written already says what it said before.

A card says when its conversation changed on GitHub: "This conversation is resolved. Apply still
sends this." once you brought it back, "This conversation was resolved, then reopened. Check this
still fits." after a reopen, and "You've replied here since this was written. Check it's still
needed." when yours is the last word there. None of those three is part of Apply all.

**What a card offers.** A held change, a ticket edit and a held reply each have Apply, Revise and
Discard. Until the board has given a ticket edit's texts, its card says "Reading <ticket> from
<board>, this can take a few minutes..." and Apply waits. When Bifrost can't read any ticket because
of the Claude Code version, the card says so until a later check gets through (see "Reading the
texts after a round"). When a read failed, it says "Bifrost couldn't read <ticket> from <board>,
check the Event log for details." with Try again and Discard, and a text that's too long says "That
text in <ticket> is too long for Bifrost to edit, so you'll need to handle this one yourself." with
only Discard. With the field not set up it says "Turn on ticket edits in Settings to apply this from
here." After a write Bifrost couldn't confirm, only the reply is left to send (see "Applying a
ticket edit"). A choice has its options, with "Suggested" on the one the session suggests, then
Something else and Dismiss. Discard and Dismiss do the same, and leave the comment to you. A choice
and a question have nothing to discard, so they have Dismiss. A question and the CI card have a box
for "Your answer" (up to 2,000 characters), Revise opens one for "What should change?" and Something
else one for "What would you like instead?", and Send only goes once the box has some text. A card
only offers what works right now: nothing while a click on it is on its way, and only Apply while an
Apply or the PR's running round has it (see "When a round starts").

**After a click.** A proposal that went says so, as in "Pushed 4f2a91c, replied and resolved.",
"Pushed 4f2a91c." for a held CI fix, "Updated <ticket>, replied and resolved." or "Replied and
resolved." Revise and Redo show "Revising...", and a pick, your own option or a typed answer shows
"Working...", for as long as the round waits or runs. When it fails or you cancel it the card goes,
as nothing works on it any more. The row says why with Try again, which takes your answer along, and
a CI card is back with your answer kept. The reworking cards are only in memory, so after a restart
an item you sent back stays hidden until its round ends and brings the next proposal. An answer that
couldn't go says "Couldn't send this. Try again." and keeps its buttons and what you typed, and so
does a Revise or a Redo. Nothing you type or paste is cut. Over 2,000 characters it isn't sent and
the card says so.

A card that's out of date says "Someone pushed to the PR and this change doesn't apply cleanly any
more." (or "Someone changed <ticket> since this was written." for a ticket, and the CI text for a
held CI fix) with Redo and Discard, or only Discard on a held CI fix. A card that can't apply as it
is keeps what it would send and says why, such as the workflow scope text (see "The workflow
scope"). An Apply that didn't go shows its reason in the same way and keeps the buttons (see
"Applying a proposal" for the texts), until you click again or the card's proposal changes. An Apply
that ends out of date has already marked the card's question, so the card offers Redo from the
state, or only Discard on a held CI fix. A ticket write that Bifrost couldn't confirm is kept in the
same way.

A round or a poll can take a card's proposal away just as you click Apply. That card says "This
proposal has changed, so it can't be applied." with no buttons, unless the comment gets a new
proposal, which brings its card back as usual. The flow is handed the card as it was at the click,
so this works even when the proposal went before the Apply could start.

**Apply all.** `ProposalsFlow.applyAll` applies the cards you've ticked in one go, once there are
two that can (see "Applying a proposal" for what it does). `applyAllCount` counts the ones that can,
so a held change with a card that's busy with another click stays out of the count, as it stays out
of the Apply, and so does one you've answered on GitHub or whose fix is in your draft. It takes each
with the question you saw, and leaves out one that has another by now. Each card says how its own
Apply went while the others still go. The PR Workspace has the button and the sheet (see
[Apply all](review-window.md#apply-all)).

**CI.** On a held CI fix, Revise goes to a CI round rather than a comment round, and the card says
it's reworking until that round takes your notes. Out of date, a held CI fix only offers Discard,
since its head has moved or its checks have passed and there's nothing left to redo (see "CI").

When it was Bifrost that couldn't start or finish the round, a hint changes nothing, so the CI card
has Try again in place of the box, or only Dismiss where the same again can't work. Try again takes
the question away and starts one CI round, which looks at the checks again first.

For the CI card, Send starts one CI round in the PR's request session and allows one more fix,
while Dismiss stops the CI rounds on that head and starts nothing. The card only shows while "Fix
failed checks automatically" is on and confirmed and the question is about the PR's current head.
Your answer belongs to that question, so if a new push brings a new question while you're typing,
the box starts empty again and an answer never goes to a question you didn't see.

`ProposalsFlow` (`BifrostReviews/Services`) gives the cards and runs the clicks, and `ProposalCards`
and `ProposalTexts` hold each card and its texts. The PR Workspace keeps one flow for each PR you've
had open (`PageProposals`) until Reviews stops, and what you typed is saved with the PR's draft.
`ProposalCardsTests`, `ProposalsFlowTests`, `TextDiffTests` and `HeldPatchTests` cover them, and
`ReviewsPartsTests.aRowWithProposalsOpensThePRWorkspace` and
`ReviewsPartsTests.applyGoesThroughTheRounds` cover them on the open store.

### Where the panel lives

The Reviews panel lives in `BifrostReviewsUI/UI/` (`ReviewsPanel`, `ReviewRowView`, `TrustStrip` and
`ReviewsPanels`), and it reaches the services only through `ReviewsPanelLinks`. What a row's menu
and buttons offer is a rule, so `ReviewsMenu` is in `Model`. `ReviewsMenu+Show.swift` shows it, and
what a choice asks for is in `ReviewsMenu+Command.swift`, as the PR Workspace asks the same. The app
joins them to the store, the watcher, the clones, the review window and the flows of Approve and the
proposals in `BifrostApp/Services/ReviewsParts.swift`, which also gives the rounds the workflow
scope the watcher knows. `BifrostReviewsUI` is a module of its own that only the app uses. What its
views share with the rest of the interface is in `BifrostWindows`, such as the menu, or in
`BifrostLook`, such as the text of a comment (`Prose`). The trust panel is in `BifrostWindows` too,
as New session needs it with Reviews off. `ReviewsPanelTests` and `ReviewsPartsTests` cover it.

## Settings > Pull requests

Settings > Pull requests has one row for each Reviews setting (`ReviewsSettingsRow`), grouped as
`SettingsTable` says. The group with the models is called Huginn, and it has a line under it that
says what the name is: "Reviews pull requests, answers comments, and fixes conflicts and failed
checks."


| Row | Control | Default |
| --- | --- | --- |
| Watch GitHub | Switch; each turn-on asks first | Off |
| Open Reviews in PR Workspace | Switch. When it's off, the Reviews button in the side bar opens the panel, and so does a notification unless it's about something only the PR Workspace can answer or apply | On |
| Address comments on my PRs automatically | Switch; each turn-on asks first | Off. A settings file from before 2.0 that doesn't name it still reads as on, see the consent below |
| Resolve merge conflicts automatically | Switch; each turn-on asks first | Off |
| Push resolved merges automatically | Switch; each turn-on asks first | Off |
| Fix failed checks automatically | Switch; each turn-on asks first | Off |
| Sign commits through GitHub | Switch | Off |
| Add an AI co-author line to commits | Switch | Off |
| Show team requests | Switch | On |
| Maximum PR sessions | Number from 1 to 10 | 3 |
| Snooze time | 15 or 30 minutes, or 1, 2, 4 or 8 hours | 1 hour |
| GitHub poll interval | 1, 2, 5 or 10 minutes | 2 minutes |
| Model for request sessions | Claude Code default, Fable, Opus, Sonnet or Haiku | Claude Code default |
| Model for review sessions | The same choices | Claude Code default |
| Ticket edits | A check box and a Write tool picker for each of Acceptance criteria, Description and Title | Acceptance criteria and Description ticked, no tools |
| Folders Huginn can read | A field with Add, and the list with a Remove button on each entry | Empty |
| Repositories to ignore | A field with Add, and the list with a Remove button on each entry | Empty |
| Git identity | The name and email of git in Bifrost's clones, to read | None |
| Saved copies | The list, with Show in Finder and Delete on each entry; Delete asks first | None |
| Remove all copies | A Remove button; it asks first | None |

Turning on Watch GitHub, or any of the four settings that let Bifrost work on your own pull requests
by itself (comments, merge conflicts, pushing the merges and failing CI), first shows Bifrost's own
confirm dialog, and Cancel leaves the box off. The question of Watch GitHub doesn't promise any of
that work, since each kind has its own question (user decision, 2026-12-23). "Resolve merge
conflicts automatically", "Push resolved merges automatically" and "Fix failed checks automatically"
are new to this app, and their rows sit straight after the comments row. Turning any of them off
needs no confirm.

> **Watch GitHub?** Checks your review requests and pull requests every few minutes with your gh
> login. Repositories are copied to this Mac, and each copy asks for trust once. Huginn's reviews
> start on a click and stay on this Mac until you send them. Work on your own pull requests is only
> automatic where you turn it on.

> **Address comments automatically?** Huginn fixes or answers each new review comment. Fixes are
> pushed to your branch, replies posted and conversations resolved. Never force-pushes, merges or
> approves. Earlier comments wait for Address comments.

> **Resolve merge conflicts automatically?** Huginn merges the base branch in a separate copy and
> resolves the conflicts, once for each new conflict. The merge stays on this Mac until you push or
> discard it. Never rebases or force-pushes. Includes pull requests that have conflicts now.

> **Push resolved merges automatically?** Merges are pushed before you see them, unless something
> requires attention, such as a push that may dismiss an approval. Merges that are waiting now stay
> until you push them.

> **Fix failed checks automatically?** When GitHub Actions fails, Huginn reads the logs and your
> code, then pushes a fix to your branch or re-runs flaky jobs. Unclear cases become a question. At
> most two fixes and one re-run for each commit you push. Includes pull requests that are failing
> now.

Add an AI co-author line to commits sits under Sign commits through GitHub, with the hint "Adds a
Co-Authored-By line with the model to each commit Bifrost pushes." It saves straight away with no
confirm either way, and "AI credit" covers what it adds and when a round takes it.

Folders Huginn can read has the hint "Huginn can read these as well as the folders of your
build tools. Known places that hold logins stay closed." Add checks the folder on your disk first
and says on the row why it doesn't take one: "Type a full path, such as ~/.foo.", "There's no folder
at that path.", "That's too much to open. Pick a folder inside it.", "That folder holds logins, so
it stays closed.", "A path with * ? [ ] { or } can't be opened.", "That folder is already in the
list." or "You can keep up to 20 folders." A change counts from the next round.

Explain without asking lists the repositories where you've told Explain to share code without asking
(`docs/behaviour/review-window.md`, "Explain"), each with a Remove button. It has the hint "In these
repositories, Explain shares the code you select with Claude Code without asking first." It comes
after Model for review sessions, and it's only there while Explain is on and there's a repository in
it, so it isn't in the table. A search for "reviews" shows it, but one for its own label doesn't.

Git identity is the name and email that git commits with in Bifrost's clones, such as "Ada Example
<ada@example.com>". git is asked in each clone, as an `includeIf` in your git config can give one a
different email from your home folder, and nothing goes over the network. When the clones differ,
each identity has a line with its repositories. "Not set" is a clone where git has no name or email,
so a round there can't commit, and "No copies" means there's no clone that git can read yet. The row
is read together with Saved copies.

Saved copies lists what Bifrost kept of the pull requests it's finished with, under the hint "Copies
of finished pull requests with work that isn't on GitHub. Kept until you delete them." Each entry
has the pull request, the reason and the size, such as "2 files that aren't on GitHub (a.swift,
b.swift). 1.2 GB". Commits that are only in Bifrost's clone have no folder of their own, so their
entry gives their IDs and Show in Finder opens the clone. The section reads the list when it opens
and after each Delete and Remove all copies. Without Claude Code there's no Reviews to ask, so the
row says "Not available" rather than "None", and Remove all copies says why it can't. Delete asks
first, and takes the commits along:

> **Delete this saved copy?** owner/repo#7. This can't be undone. 2 files that aren't on GitHub
> (a.swift, b.swift).

Remove all copies asks first, then sends each copy the way of a finished one and deletes Bifrost's
clones. A clone stays when there's a saved copy or a commit from it, since git's side of those is in
the clone, or when a change on a card or a finished merge waits in it and isn't on GitHub yet, or
when there's something in it that Bifrost can't check: a branch, a stash, a worktree or a file of
yours, or a copy whose session it couldn't stop or that a terminal has open. The row then says which
clones stayed: "Bifrost kept its copy of owner/repo, because there's saved work or a waiting change
in it, or something Bifrost couldn't check. Look under Saved copies first." A failure shows on the
row too, and so does a clone that git can't read: "git couldn't read
~/.bifrost/reviews/repos/owner/repo, so Bifrost left that folder alone. Delete by hand to have the
repository copied again." That one has a Show in Finder button, which selects the folder in Finder.

> **Remove all copies?** Deletes Bifrost's copies of your repositories, Huginn's sessions that use
> them and queued reviews. Work that isn't on GitHub moves to Saved copies, and the copy of that
> repository is kept. Your own checkouts and pending reviews on GitHub aren't touched.

While Reviews runs, the removal waits for the clone that's running, and then the set-up runs again
straight away with the last poll, so the repositories of your open pull requests get copied again.
With Watch GitHub off nothing stops a session, so a copy that one runs in stays, and it takes the
lock of the Reviews folder for the removal or a Delete, so it never touches the clones of another
copy of Bifrost that's running Reviews.

Ticket edits sets what a ticket proposal can change on your board, under the hint "Proposals can
edit these fields of a ticket on your board." Each of the three fields has a check box and a Write
tool picker, which offers "No tool" and the tools of the connection for the ticket changes whose
names have a write word (see "Which tools only read" and "Connections" in `daily-update.md`), each
shown by its name after the server's prefix, leaving out any tool with "delete" or "remove" in its
name. The list comes from the last read of your MCP servers, and the row has its own Find servers
button for that, which runs the same read as the one in Settings > Daily update and shares its
result, so until one of them has run the picker only shows "No tool" and the tool that's already
saved. A proposal can only edit a field that's ticked and has a tool, and Bifrost lets the job use
that one tool and no other that writes. If the tool can set more than the field, such as a status,
it's only the job's instructions that keep it from that. A saved tool with "delete" or "remove" in
its name counts as no tool, even if the settings file was edited by hand to name one. Each change
saves straight away into the Daily update block, next to the board, and a tool that isn't one of the
board's is refused on the row (see "Ticket edits" above for the file form).

The ignore list works like the list of slash commands. Enter or Add saves the typed entry in its
clean form, trimmed and in lower case, and closing Settings saves it too. An entry the list can't
take shows its reason on the row (see "The rows" for the reasons), and the field keeps your text.

What works on the open store, and what happens after each poll, is in `OpenReviews`, which
`ReviewsParts` makes at each open. `ReviewsParts` itself holds the store, the GitHub client and the
watcher, and follows these settings:

- Turning Watch GitHub on opens the store, which takes the lock, and starts the watcher. A store
  that can't open still gets a watcher, which never polls, and the panel shows why. Turning it off
  stops the polls, tells the health log that Reviews stopped, closes the store and frees the lock.
  Opens, closes and the edits Reviews makes to the settings run one at a time on one worker, so two
  stores of one run never fight over the lock. Turning it off or quitting stops the rounds at once,
  and the store closes only after each round has ended (each git of a round stops within a second),
  so no git, gh or claude of a round outlives Reviews. Quitting waits (within its usual 2 s) until
  the last save is on disk and the lock is free. A click such as Snooze, Remove or the consent
  changes the state at once and the save follows, so a change made just before you quit isn't lost.
- Every other Reviews setting, plus Row flash and macOS notification, goes straight to the watcher,
  so a change to Show team requests or the ignore list rebuilds the rows, and a new poll interval
  applies to the wait that's running.
- Each of the four settings that work on your own pull requests by themselves has a consent, all
  kept in the state: `autoFixConsent` for the comments, `conflictConsent` for merge conflicts,
  `mergePushConsent` for pushing the merges and `ciConsent` for failing CI. Each time the store
  opens, Bifrost turns off every one of these settings that's on without its consent, in a single
  edit of the settings, so each switch always shows what will really happen, and the Event log names
  the ones it turned off. A `settings.json` that comes from another Mac can have that, for instance.
  Only the confirmed turn-on in Settings records a consent, or a yes to the question about pushing
  merges in My PRs: once you confirm and the setting saves, Settings tells Reviews directly through
  a link (`ReviewsLinks.confirmed`), and `ReviewsConsents` records it. `AutomaticSwitch` is the four
  of them. For the comments, new work then starts from that moment
  (`ReviewsState.consentToAutoFix`); the ones for conflicts and CI don't move the start of new work,
  because their confirms say that pull requests which already conflict or fail are included
  (`consentToConflictFix`, `consentToCIFix`). Any other way a setting can become true, such as an
  edit of the settings file or the Debug test port, records nothing. If you confirm while Watch
  GitHub is off, the consent is recorded the next time the store opens in the same run, unless you
  turn that setting off first. A restart before that forgets it, and the setting goes off. Turning a
  setting off stops its work but keeps its consent. No automatic request round can start without its
  consent (`ReviewsState.allowsAutoFix`), and the same goes for the conflict and CI rounds and the
  push of a merge (`allowsConflictFix`, `allowsCIFix`, `allowsMergePush`). A re-run of failed jobs
  needs more than a check: it takes a `CIConsent`, which only `ReviewsState.ciConsent(_:)` can make,
  and only while the setting is on and the consent is recorded.

`ReviewsSectionTests`, `ReviewsRowsTests` and `ReviewsPartsTests` cover the section, its search and
the consents.
