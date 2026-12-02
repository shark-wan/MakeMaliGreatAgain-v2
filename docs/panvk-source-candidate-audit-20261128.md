# PanVK v26.3.1 source-candidate audit (2026-11-28)

## Result

The upstream `panvk-kbase-v26.3.1` release tag is not a newer PanVK/Mesa source candidate for this project. It resolves to `3c82008657f3edd44cc5fbed4c2f80f8a29c90fc`; the project currently pins the reference repository at `cf70e02b918e1864cbcd746a7fefa57b96c673ce`.

A Git diff between those revisions shows no changes to `sources.lock`, `profiles/g615-v11-csf.json`, or the profile patch inputs. Both source locks pin Mesa `5a07217f034b3e50d8c7c7794f97a2df1742613b`, Mesa `26.3.0-devel`, and patch-series ID `sha256:374b7b830111a848515d3e0ec41a60b902bc57938deb420ecea7de8a03f58ecd`. The tag-to-reference diff is release-documentation-only; it does not supply a different Mesa tree or G615 CSF patch stack.

## Decision

Do not rebuild or deploy the v26.3.1 tag as a proposed KWin CSF-fault or PanVK-performance fix. It would reproduce the same Mesa and profile patch inputs already used by `scripts/build-panvk.sh`, while adding device workload risk without changing the implementation under test. Keep the existing Mesa pin until a candidate has an actual source/patch delta and can be independently built, smoke-tested, benchmarked, and staged with rollback.

The existing UID-1000 host-PID offscreen PanVK/Zink pass remains the bounded GPU evidence. The tag audit does not explain the separate CSF bus fault observed during the KWin/Plasma diagnostic, prove desktop present, or change the measured compute performance gap. Those remain open.

## Reproduction

From `/root/MakeMaliGreatAgain`:

```sh
ref=CanKaoProjects/zenithblue-oss/panvk-kbase-android
git -C "$ref" rev-parse panvk-kbase-v26.3.1^{commit}
git -C "$ref" diff --exit-code \
  cf70e02b918e1864cbcd746a7fefa57b96c673ce..panvk-kbase-v26.3.1 -- \
  sources.lock profiles/g615-v11-csf.json patches scripts/apply-patches.sh
```

The second command exits zero when the pinned build inputs match.
