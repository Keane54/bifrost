let autoMerge = "enablePullRequestAutoMerge(input: {})"
let ref = "deleteRef"
let block = """
    closePullRequest
    """
let raw = #"x unresolveReviewThread y"#
let queue = "enqueuePullRequest"
let branch = "mergeBranch(input: {})"
let revert = "revertPullRequest"
