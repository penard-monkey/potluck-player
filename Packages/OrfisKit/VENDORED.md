# OrfisKit, vendored

This folder is a copy of `sdk-swift/` from Orfis, the service Potluck Player
sends feedback through. Orfis's repository is private and this one's CI is
public, so the app keeps a pinned copy as a local package. OrfisKit is
MIT-licensed (`LICENSE`, and an SPDX line at the top of every Swift file).

Revision: `ecd5c2048be06cc5c27fbd7497d7580da554aa20`
Copied: 2026-12-09

**Do not edit these files here.** Change OrfisKit in Orfis and copy it again.
They keep their MIT headers: `scripts/check-license-headers` skips this folder.

## Copying it again

On a machine with the Orfis checkout, from the top of this repository:

```sh
rev=<orfis revision>
rm -rf Packages/OrfisKit && mkdir -p Packages/OrfisKit
git -C ~/Projects/orfis archive "$rev" sdk-swift | tar -x --strip-components=1 -C Packages/OrfisKit
```

That removes this file too: bring it back (`git checkout Packages/OrfisKit/VENDORED.md`)
and change the revision, in full, and the date above. Then run
`scripts/update-licences` and commit what it writes: About & Licences names
the revision, and `scripts/update-licences --check` fails while the two
disagree.
