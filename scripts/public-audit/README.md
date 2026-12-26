# Public history audit

From a trusted checkout run `python3 scripts/public-audit/audit.py` with Python 3.9+,
Git, authenticated GitHub CLI, curl, ripgrep with PCRE2, and 7zz. Use Gitleaks
8.30.1 or leave it off PATH for a temporary checksum-verified download.

The scan reads the GitHub repository, including pull refs and visible edit history.
It never checks out or executes repository files. A temporary directory holds the
bare repository, numbered content files and redacted report until exit. DMGs and
common release archives are also streamed through 7zz. Binary matching looks for
embedded text, without OCR or decryption.

Exit 0 means no unreviewed matches, 1 means review required, 2 means incomplete.
Each row gives a finding fingerprint, type, Git object or GitHub location, line
and review fingerprint. Lines in binaries refer to the scan representation.
Only after reviewing every row sharing the last fingerprint, add that fingerprint
and a neutral reason to reviewed.txt. Git matches are grouped by rule and first
fingerprint digit to limit repetition. A changed group requires fresh review.
Keep reports private. Repeat immediately before changing visibility.
