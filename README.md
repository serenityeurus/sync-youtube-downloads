# sync-youtube-downloads

Copies channel lines (`URL # name`, the format written by
export-youtube-subscriptions) from one file to the end of another. Lines whose URL the
destination already has are skipped. Each channel is appended as a block: the
`# name` line, then the URL line, then a blank line. You can pass a profile name
to add a yt-dlp option string and an `--output` template to the URL line.

```sh
cp sync-youtube-downloads.example.env sync-youtube-downloads.env
./sync-youtube-downloads ~/notes/pages/musicians.md channels.txt music-videos
```

appends:

```
# ODESZA
https://www.youtube.com/channel/UC... | --no-match-filters --match-filter ... --output '/downloads/music-videos/%(uploader)s/%(title)s.%(ext)s'

# Bonobo
https://www.youtube.com/channel/UC... | --no-match-filters --match-filter ... --output '/downloads/music-videos/%(uploader)s/%(title)s.%(ext)s'
```

The name sits on its own line because a `#` earlier on the URL line would
comment the URL out.

```sh
./sync-youtube-downloads ~/notes/pages/youtubers.md channels.txt   # no profile: "# name" + URL
./sync-youtube-downloads --dry-run SRC DEST music-videos           # preview the blocks
```

## Configuration

The env file holds, per profile (`music-videos` maps to `MUSIC_VIDEOS`):

| Key | Meaning |
| --- | --- |
| `PROFILE_<NAME>=<string>` | yt-dlp options written after the URL |
| `OUTPUT_<NAME>=<template>` | default output template, written as `--output '<template>'` |
| `OUTPUT_<NAME>@<channel-key>=<template>` | override for one channel; beats the default, empty turns it off |

`<channel-key>` is the last path segment of the channel URL without a trailing
`/`: `UCxxxx` for `/channel/UCxxxx`, `@handle` for `/@handle`. It is matched
case-sensitively. Values are taken literally (last occurrence wins, `export `
prefix allowed); the script shell-quotes the template, so a `'` in it is safe.
Without a profile, or without an `OUTPUT_` key for it, no `--output` is written.

## Operating

Existing destination files are not rewritten: dedup recognizes both the old
`URL ... # name` lines and the block layout, and running the same sync twice
appends nothing. Exactly one blank line separates existing content from new
blocks.

The destination is checked before anything else, so a broken destination
fails on the first run, not the day a new channel arrives. The check is the
same in real and `--dry-run` modes, and it runs even when nothing would be
appended:

- A destination that exists but can't be written (for example a read-only
  file) exits 1 with `cannot write <path>`.
- A destination that doesn't exist yet is created, so its directory must
  exist and be writable. If it isn't (missing, unwritable or not searchable),
  the script exits 1 with `cannot write <path>`.
- A dangling symlink exits 1 with `destination is a dangling symlink ...`.

To get a clean run, make the destination writable or point the script at a
different one. See `--help` for the env file lookup order, matching rules and
exit codes. Run the tests with `make ci`.
