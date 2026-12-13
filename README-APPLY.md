# Applying these changes to ssnnd0/Ghosted

Easiest: `git apply ghosted-improvements.patch` from your clone.

By hand: copy every file here into your clone (keeping paths), delete the files listed in
DELETE-THESE.txt, then run `python3 Tools/validate-pbxproj.py` (should end with "OK") and
`swift test`. None of the new Swift has been compiled yet.

To re-check the C API assumptions: `Tools/idevice-abi/check.sh` (needs Rust >= 1.85, gcc, openssl).
