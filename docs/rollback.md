# Rollback: going back to an earlier build

How installed builds are kept and how to return to the previous one when a new build misbehaves on the device.
No address is written down here: the atvloadly address comes from the environment variable `ATV_BASE`.

## Archive rule

- All IPAs live in **one archive directory** outside the repository (the IPA files are ignored by git).
- File name: `Player-<run>-<short commit>.ipa`, where `<run>` is the CI run number and `<short commit>` the
  first seven characters of the commit, e.g. `Player-342-abc1234.ipa`. The same three values appear in the
  build line of the app (Einstellungen › System) and in the log start line
  `start: App <version> (<run> · <branch> · <short commit>)`.
- Beside the IPAs lies `SHA256SUMS` in `sha256sum` format. Add a line for every new IPA:
  `sha256sum Player-342-abc1234.ipa >> SHA256SUMS`.
- The **last three installed builds stay** in the directory (see `INSTALLED.log` below). Older IPAs may be
  removed, together with their `SHA256SUMS` lines.

## Checking and installing a build

```sh
node tools/atv_install.mjs --check <archive>/Player-342-abc1234.ipa      # no network: prints and compares the SHA-256
ATV_BASE=<atvloadly address> node tools/atv_install.mjs <archive>/Player-342-abc1234.ipa
```

`--check` exits with 4 when the file does not match its `SHA256SUMS` entry; the install path runs the same
check first and stops there. After atvloadly reports `Installation Succeeded` the tool appends one line
`<ISO time>\t<file name>\t<sha256>` (\t = tab) to **`INSTALLED.log` in the archive directory**, beside the
IPA. That file is the list of what ran on the device and in which order; the previous build is the line before
the last one.

## Rollback steps

1. **Backup first.** Open the phone page of the app and, under „Sicherung“, download
   „Alle Profile mit Schlüsseln herunterladen (verschlüsselt, Bestätigung am Fernseher)“. Keep the file until
   the rollback is checked.
2. **Install the previous IPA.** Take the file name from the second-to-last line of `INSTALLED.log`, run
   `--check` on it, then install it with `atv_install.mjs` as above.
3. **Check the app on the device:**
   - all profiles are there, no „Profile nicht lesbar“ page;
   - „Weiterschauen“ shows the same entries as before;
   - the addons of the profile are listed and load;
   - account sync: „Jetzt abgleichen“ finishes without an error.
4. **Check the log.** The start line of the remote log names the build that now runs:
   `start: App <version> (<run> · <branch> · <short commit>)` must match the installed file name.
   `python3 tools/log_stats.py <log file>` lists it under `builds`.
5. If profiles or progress are missing, restore the backup from step 1 with
   „Sicherung wiederherstellen“ on the phone page.

## Warning: older builds and newer data

An older build may not read data written by a newer one (profiles, progress, settings stored in a newer
format). It may show „Profile nicht lesbar“ or fall back to defaults. That is why the backup comes first and why
step 3 checks the data before the device is used normally. Going forward again (installing the newer build over
the older one) is the same procedure.
