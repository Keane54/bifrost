# Random histories for Since last review

"Since last review" shows what an author did after your review, and a mistake in it hides code from
you ([the behaviour](../../docs/behaviour/review-diff.md)). So its rule isn't only tested on
histories somebody thought of. `histories.py` makes random ones, small stacks and single branches,
in which every changed line says whose it is, and writes them as text files that Git can read. The
Swift tests then build each and check that nothing of the author's is missing from the answer, that
other people's work that's new in the diff is mentioned, and that the diff is never called the same
when it isn't.

CI runs the fixed histories in `Tests/BifrostReviewsTests/Fixtures/Since`, which needs neither this
nor Python. Run this by hand when the rule changes, or when there's a new version of Git:

```sh
python3 scripts/since-review/histories.py .build/histories seeds
python3 scripts/since-review/histories.py .build/histories 5000 200
BIFROST_SINCE_HISTORIES="$PWD/.build/histories" scripts/run-sandboxed.sh swift test \
  --package-path Packages/Bifrost --scratch-path .build/pkg --disable-sandbox \
  -Xswiftc -warnings-as-errors --test-product BifrostReviewsTests --filter SinceReview
```

The first line makes the ones that once went wrong, and the second 200 others from seed 5000, at
about one a second. The same seed always gives the same history. When one goes wrong, copy its two
files to the fixtures, write the right answer in the `.json` as the others have it, and add the
seed to `seeds.txt`.

A clean run says that nothing was hidden in that many made-up histories, and no more. They never
have two edits on the same line, and no renames, moved folders, line endings, binaries or
submodules. The fixed ones have one or two of each.
