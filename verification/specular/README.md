# Delta Kernel protocol checks with Specular

These are bounded checks of hand-translated algorithms, not verification of Rust. Each finding
below has a Rust regression at the affected API. For earlier findings, see the local
`research/specular-pre-main-rebase` audit branch; this branch carries fixes forward only after
checking the current upstream code.

## Publication retry after cleanup

The [Delta protocol's cleanup rule][cleanup] lets a writer remove the staged file at a retained
checkpoint version while keeping the published JSON. A retry could stop at that version: the
default engine tried to read the missing source before checking for the existing destination.
It now returns `FileAlreadyExists` if the destination exists, without replacing it. If neither
file exists, it still returns the source error. A regression retries a partially published batch
after staged-file cleanup and verifies that publication resumes without skipping a version.

```bash
cargo test -p delta-kernel-unity-catalog --all-features publish_retries_after_cleanup_of_an_already_published_staged_commit
```

`PublishRetry.tla` models publication and cleanup. `publish-retry.cfg` passes 80 distinct
states; `publish-retry-source-first.cfg` reproduces the old behavior and must exit 12.

## Publication order at the batch boundary

A batch can be contiguous internally and still start after a gap. To enforce the
[publication order rule][publishing], Unity Catalog checks the first commit's published
predecessor before copying. If cleanup removed the predecessor, publication may continue only
if the first commit is already published. The regression verifies both rejection before any
copy and successful retry after cleanup. This check adds one storage HEAD to the usual path.

```bash
cargo test -p delta-kernel-unity-catalog --all-features publish_requires_a_predecessor_for_the_first_new_commit
```

`publish-retry-prefix.cfg` passes 8 states; `publish-retry-prefix-unchecked.cfg` reproduces the
missing-predecessor counterexample and must exit 12.

## Run the models

With a [Specular](https://github.com/specular-org/Specular) checkout and its TLC jars installed,
set `SPECULAR_REPO` to the absolute checkout path and run from the repository root:

```bash
out=$(mktemp -d)
cp verification/specular/*.{tla,cfg} "$out/"
(
  cd "$out" || exit 1
  for cfg in publish-retry*.cfg; do
    bash "$SPECULAR_REPO/scripts/tlc/run_model_check.sh" \
      -s PublishRetry.tla -c "$cfg" -w 2 -m 512M -M 128M -t 2
    printf '%s: exit %s\n' "$cfg" "$?"
  done
)
```

[cleanup]: https://github.com/delta-io/delta/blob/813d5e0feb857aa2f40960d18440ef54ed0cf34e/PROTOCOL.md#metadata-cleanup
[publishing]: https://github.com/delta-io/delta/blob/813d5e0feb857aa2f40960d18440ef54ed0cf34e/PROTOCOL.md#publishing-commits
