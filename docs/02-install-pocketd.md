# Part 2: Install pocketd

`pocketd` is the Pocket command line tool. I used v0.1.37. Pick the
archive for your platform (`uname -s` and `uname -m` if you are unsure;
`x86_64` means amd64, `arm64` or `aarch64` means arm64):

| Platform | Archive | SHA-256 |
| --- | --- | --- |
| Linux amd64 | `pocket_linux_amd64.tar.gz` | `e0c5d10bbfcc8cff23736a1b02b7e4066e4681f2b1d1a9596345fd8cedaa21be` |
| Linux arm64 | `pocket_linux_arm64.tar.gz` | `a8e044b554567627871e40573446d37eeeede3786754e76f03e7d6f4f4340121` |
| macOS amd64 | `pocket_darwin_amd64.tar.gz` | `6f1dd7d5ade11f0f73742fcb7fb61ddf04fd38b1d294fe20bc265357a43bfa1b` |
| macOS arm64 | `pocket_darwin_arm64.tar.gz` | `b945d77e92d614fb2c61b053a570ae4742b8b4b344f17889a5ac0f9b0b54200c` |

Those checksums are from the v0.1.37 release checksum file, fetched
2026-12-11 (evidence 01). Download your archive and the checksum file,
verify before extracting, then install:

```bash
ARCHIVE="pocket_linux_amd64.tar.gz"   # set yours from the table
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/$ARCHIVE"
curl -LO "https://github.com/pokt-network/poktroll/releases/download/v0.1.37/release_checksum"
grep "$ARCHIVE" release_checksum | sha256sum -c -
# macOS: grep "$ARCHIVE" release_checksum | shasum -a 256 -c -
tar -xzf "$ARCHIVE"
./pocketd version
```

Expected, with your archive name:

```text
pocket_linux_amd64.tar.gz: OK
```

Then `./pocketd version` prints `0.1.37`. Never extract or run an archive
whose checksum fails. Put the binary on your PATH:

```bash
mkdir -p "$HOME/.local/bin"
install -m 0755 pocketd "$HOME/.local/bin/pocketd"
pocketd version
```

If `~/.local/bin` is not on your PATH, add it, or set `POCKETD_BIN` to the
full path for the scripts in this repo.

---

[Previous](01-run-the-backend.md) · [Tutorial home](../README.md) · [Next](03-parameters-id-and-price.md)
