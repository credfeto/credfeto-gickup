# credfeto-gickup

## Backup service

`update` installs `backup/git-backup` as a systemd service, `gickup-backup.service`, run nightly at 03:27 (Europe/London) by `gickup-backup.timer`. A run missed while the host was off happens at the next boot. It mirrors, as bare repositories laid out as `<site>/<owner>/<repo>.git` under `/data/gickup`:

- every repository of each GitHub owner (user or organisation) in `GICKUP_BACKUP_GITHUB_OWNERS`, archived and forked ones included, with no star or age filter: the token owner's own repositories over SSH, an organisation's over HTTPS, and another user's public repositories over HTTPS. Repositories of any other GitHub owner, starred ones included, are not backed up;
- the token owner's own gitlab.com projects, over HTTPS, unfiltered.

Only branches and tags are fetched. A mirror is never deleted: one that is no longer listed upstream (deleted or renamed) is kept and reported as `Not listed upstream, kept: <path>` at the end of the run, and one whose GitHub owner is not in `GICKUP_BACKUP_GITHUB_OWNERS` as `Not in GICKUP_BACKUP_GITHUB_OWNERS, kept: <path>`. One repository failing does not stop the others; the run fails at the end with the count.

The service runs as the `gickup-backup` system user, which `update` creates and hands the mirrors to. The host needs `git`, `openssh`, `curl` and `jq`.

### Credentials

These files in the checkout are git-ignored, and the service reads them through systemd credentials:

| File                | Used for                                                                                             |
|---------------------|------------------------------------------------------------------------------------------------------|
| `auth/github.token` | GitHub personal access token: the API listing, and HTTPS fetches of the other owners' repositories   |
| `auth/gitlab.token` | gitlab.com personal access token (`read_api` and `read_repository`)                                  |
| `ssh/id_github`     | SSH key for fetching the token owner's own GitHub repositories                                       |
| `ssh/known_hosts`   | Optional: GitHub's host keys. Without it, the key seen on the first connection is pinned             |

The tokens never reach a command line, the environment or a mirror's config.

### Settings

Set in `.env` in the checkout's root:

| Variable                      | Default                                                   | Meaning                                                                          |
|-------------------------------|-----------------------------------------------------------|----------------------------------------------------------------------------------|
| `GICKUP_BACKUP_DEST`          | `/data/gickup`                                            | Where the mirrors live; run `./update` after changing it                         |
| `GICKUP_BACKUP_GITHUB_OWNERS` | `credfeto funfair-tech dnyw4l3n13 steward-warden prpixie` | Space-separated GitHub users and organisations whose repositories are mirrored   |
| `UPDATE_MINUTE`               | `50`                                                      | Minute of each hour `gickup-update.timer` runs `update`; see "Scheduled updates" |

### Running it

Run a backup now, and read its log:

```sh
sudo systemctl start gickup-backup
sudo journalctl -u gickup-backup --since today
```

A dry run lists what would be cloned, fetched and reported, and writes nothing:

```sh
sudo systemctl set-environment GICKUP_BACKUP_DRY_RUN=true
sudo systemctl start gickup-backup
sudo systemctl unset-environment GICKUP_BACKUP_DRY_RUN
```

Stopping the service (`sudo systemctl stop gickup-backup`) lets the repository being fetched finish, for up to 500 seconds, then stops before the next one.

## Scheduled updates

`update` installs and enables `gickup-update.timer`, which runs `update` as root every hour at minute `UPDATE_MINUTE` (from `.env`; default 50) through `gickup-update.service` and the `/usr/local/sbin/gickup-update` link to the checkout's `update`. A run:

- is skipped, with exit 0 and a log line, while `gickup-backup.service` is running, so a backup is never interrupted; the next slot updates instead;
- pulls the checkout (`git pull --ff-only`, as the checkout's owner when run as root) and re-runs the new `update` when that changed it;
- installs the backup service (`backup/install`) and the host firewall (`firewall/configure`) only when the pull brought new commits. A manual `./update` always installs;
- re-renders and reloads the timer only when `UPDATE_MINUTE` or the units changed.

A manual run, the timer and `gickup-firewall-sync.service` share `/run/gickup-update.lock`, so only one of them pulls the checkout at a time: a timer run waits up to 120 seconds for it and is then skipped (exit 75, a success for the unit), a firewall sync that finds it held skips that run (exit 0), and a manual run fails with `Another update is already running`. A failed run, including an `UPDATE_MINUTE` that is not a single minute 0-59, exits non-zero and shows in `systemctl --failed`. Run `./update` after changing `UPDATE_MINUTE`.

```sh
systemctl list-timers gickup-update.timer
sudo journalctl -u gickup-update --since today
```

## Host firewall

`update` runs `firewall/configure`, which locks the gickup host's egress down with one nftables table, `inet gku_egress`, built and loaded by `firewall/egress`:

| Chain      | Traffic          | Allowed                                                                                                                                                                                                         |
|------------|------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `host_out` | host -> anywhere | DNS to the fleet's DNS servers, NTP to the router, HTTPS to the proxies, journald uploads to monitoring, GitHub over SSH and HTTPS, gitlab.com, Cloudflare, chaotic-aur, pkgstats, the Arch WKD, ICMP           |

Ingress needs nothing extra: nothing on the host listens apart from SSH, which is left to the host's base configuration.

The whole table, address sets included, is replaced in a single `nft -f` transaction: a refresh never makes firewalld reload, and a ruleset that fails to load leaves the previous one in place. firewalld keeps the host's base zones and never sees this table.

Two timers keep it current:

- `gickup-egress-refresh.timer` (30 seconds after boot, then every 10 minutes) rebuilds the table's address sets for destinations without a stable address: names resolved from DNS (a name that does not resolve keeps its last good addresses), plus GitHub's and Cloudflare's published ranges (`firewall/github-egress-ranges` and `firewall/cloudflare-egress-ranges`). It only loads the table when it differs from the loaded one.
- `gickup-firewall-sync.timer` (every 15 minutes) pulls the checkout and re-runs `firewall/configure` when anything under `firewall/` changed since the commit it last applied. It holds the update lock while it runs and skips while `update` is running. Backup service changes wait for `update` (see "Scheduled updates").

The `Repo: Update egress ranges` workflow regenerates the two range files daily and commits any change to main, refusing a list that has shrunk by more than a fifth.

`GICKUP_FIREWALL_ENFORCE` in `.env` is the only switch. Unset or anything other than `true` is observation mode: every rule is in place, but traffic that matches none of them still flows and is logged with the prefix `gku-egress-unmatched:` (rate-limited to 30 a minute). Run in observation mode through at least one nightly backup (`gickup-backup.timer`) and check the journal for anything legitimate that is not covered:

```sh
sudo journalctl -k --since -1d | grep 'gku-egress-unmatched'
```

then set `GICKUP_FIREWALL_ENFORCE=true` and run `./update`. To see the live egress rules:

```sh
sudo nft list table inet gku_egress
```
