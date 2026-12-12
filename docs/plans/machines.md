# Plan: Machines

Status: in progress. Steps 1–5 are done: the shared file-system layer, the
model with storage and migration, the Machines tab (Files and Terminal list
machines), SFTP places in Files, and one shared SSH connection per machine.
Step 6 is done too: "Copy to…" goes straight from the source machine when it
can, and through the phone otherwise. Several addresses (step 7) are next.

## Why

Today one computer shows up twice: a Files (SMB) connection and a Terminal
(SSH) connection, each with its own address, login and icon, and nothing links
them. That causes:

- Duplicate setup and edits. Change the Mac's address or password and it has
  to be fixed in two places.
- "Copy to…" lists SSH connections rather than computers.
- No direct machine-to-machine transfers. To run `rsync`/`scp` on the source
  computer, the app has to know that *this* SMB share and *that* SSH login are
  the same machine, and where the share lives on that machine's disk.
- Files can't browse a computer that only has SSH (no file sharing).

## Model

```
Machine
├─ id, name, icon
├─ location: automatic | local | remote        (existing Local/Remote tag)
├─ addresses: [Address]                         (ordered; first reachable wins)
│    e.g. macbook.local (home network), 100.x.y.z (Tailscale)
├─ smb: SMBService?
│    ├─ username, password (Keychain), useEncryption
│    └─ shares: [Share]
│         └─ name, localPath?    e.g. "joey" → "/Users/joey"
├─ ssh: SSHService?             (SSH also gives SFTP)
│    ├─ port, username, password/key (Keychain)
│    ├─ startFolder?            where SFTP browsing opens
│    ├─ useInTerminal          listed in Terminal (default on)
│    └─ useInFiles             home folder is a place in Files over SFTP (default on)
```

Notes:

- A machine needs at least one service.
- `localPath` on a share is what makes direct transfers possible: a file at
  `share:/Movies/a.mkv` is `/Users/joey/Movies/a.mkv` on the machine itself.
  It's optional. Without it, transfers go through the phone.
- SMB and SSH logins are kept separate (they differ sometimes), with a "same as
  SSH" shortcut in the form.

## Tabs

Decided: a Machines tab for setup, while Files and Terminal stay separate tabs
so the tab matches what you came to do. A terminal can stay open while you
switch to Files for the same machine, and back.

Tab order: **Files · Terminal · Machines · Settings**. Files and Terminal are
the everyday tabs; Machines is mostly setup.

| Tab | Shows |
|---|---|
| Machines (new) | All machines. Add/edit a machine, turn SMB/SSH on or off, and choose whether it shows in Files and Terminal. Can also show live status (reachable, open sessions). |
| Files | Machines with SMB **or** SSH. Opening one lists its *places*: each SMB share, plus **Home folder** (SFTP) if it has SSH. One place opens straight in. |
| Terminal | Machines with SSH. |
| Settings | Unchanged. |

- Both SMB and SFTP appear as places, and you pick by tapping where you want
  to go. SSH has two switches, **Use in Terminal** and **Use in Files
  (SFTP)**, so a machine can be in Files only by its shares, only over SFTP,
  or both.
- Where a machine appears follows from those: Files if SMB is on or SSH's
  "Use in Files" is, Terminal if SSH's "Use in Terminal" is. Copy To lists
  every machine with SSH.
- Machines hidden from a tab by the earlier per-tab "Show In" switches keep
  that: the hidden tab's SSH switch starts off, and shares hidden from Files
  get a "Show Shares in Files" switch in the form.
- Machines are added in one place, the Machines tab. Files and Terminal
  have no + of their own; their empty states point there.

### One SSH connection per machine

SSH carries several channels over one connection, so a machine's terminal
shells and its SFTP browsing share a single login and connection instead of
opening one each.

Built as `SSHConnectionPool` (`unibrow/SSH/`):

- Terminal, Files and Copy To each take a lease on the machine's connection
  and open their own channel on it (a shell, or SFTP). Leaving one closes only
  its channel.
- The connection closes 20 seconds after the last lease is released, so going
  back and reopening the machine doesn't log in again.
- If it drops, whatever opens next connects again, and everything after that
  shares the new connection. If the connection died without anyone noticing
  yet (common after the phone changes networks), opening a shell or SFTP
  tries once more on a new connection.
- Changing a machine's address, port or username starts a new connection; the
  old one closes as soon as nothing is using it.
- A new host key is asked about once, by whichever screen connects first.
- "Test Connection" in the machine form still logs in separately, so it
  really checks the login.
- The Machines tab shows what's using each connection ("Open in Terminal and
  Files"), and an open connection counts as SSH being reachable.

### Which to use

| Machine | Easiest for Files |
|---|---|
| Mac | Either: SMB via File Sharing, SFTP via Remote Login |
| Windows | SMB (built in) |
| NAS | SMB |
| Linux / Bazzite / VPS | SFTP (works wherever SSH does; Samba needs installing, firewall and SELinux setup) |

SMB is usually faster on a home network, especially for scrubbing video. SFTP
needs no setup beyond SSH and is always encrypted.

## Future services (e.g. Jellyfin)

Anything a computer serves on a port is another service on that machine, next
to SMB and SSH. Jellyfin running in Docker on Bazzite is reachable at the
machine's address plus a port (`bazzite.local:8096`), so it goes inside the
Bazzite machine rather than being a machine of its own:

```
Machine "Bazzite"
├─ addresses: bazzite.local, 100.x.y.z (Tailscale)
├─ ssh: ✓
├─ smb: —
└─ jellyfin: port 8096, signed in as joey   (optional full URL override)
```

- It shares the machine's addresses, so switching between home and Tailscale
  covers it too.
- The Machines tab shows its status beside the others (SSH ✓, Jellyfin ✗), so
  "the container is down" looks different from "the machine is off".
- It's only its own machine when it isn't on one of yours (a friend's server,
  or one behind a domain): a machine with just a Jellyfin service. The URL
  override covers Jellyfin at home reached through a domain.
- Jellyfin browses a library (posters, seasons, continue watching), not
  folders, so it gets its own intent tab: **Files · Terminal · Library ·
  Machines · Settings**, which is the five tabs iOS shows before "More".
  Machines with Jellyfin appear there, with a "Use in Library" switch like
  SSH's.
- Playback reuses the existing players; Jellyfin streams over plain HTTP.
- With SSH on the same machine: a **Restart container** button when Jellyfin
  is down but SSH is up (`docker restart jellyfin`), and **Show in Files** for
  a movie, using a per-machine path mapping from the container's paths
  (`/media/movies`) to the host's (`/home/bazzite/movies`).

The same pattern fits other services running in Docker (Home Assistant, Plex,
a web dashboard).

## Shared file-system layer

One protocol both SMB and SFTP implement, so browsing and transfers don't care
which is which:

```swift
protocol RemoteFileSystem {
    func list(_ path: String) async throws -> [RemoteEntry]
    func read(_ path: String, range: Range<Int64>) async throws -> Data
    func write(_ path: String, data: Data, at offset: Int64) async throws
    func stat(_ path: String) async throws -> RemoteEntry?
    func makeDirectory(_ path: String) async throws
    func rename(_ from: String, to: String) async throws
    func remove(_ path: String) async throws
}
```

- SMB: wraps `SMB2Manager` (AMSMB2), as `SMBStore` does today.
- SFTP: wraps Citadel's `SFTPClient` (built in "Copy to…").
- Transfers become "copy from one `RemoteFileSystem` to another", so SMB→SFTP,
  SFTP→SMB, SMB→SMB and SFTP→SFTP all work. Copy To can then target an SMB
  share as well as an SSH machine.
- Thumbnails, both video players, the image viewer and Get Info already work
  through byte-range reads, so they work over SFTP once they use this layer.

## Transfers

1. **Through the phone** (built first): read chunks from the source, write
   them to the destination. Works for any pair with no setup. Limited by the
   phone's Wi-Fi, and the app has to stay open (iOS gives ~30s in the
   background for this kind of connection).
2. **Direct** (built, step 6): when the machine the file is on has SSH, the
   phone runs the copy *on that machine* (`DirectTransferScripts`):
   `ssh destination 'cat > .name.unibrow-partial' < file`, in the background
   with hangups ignored so it survives the app closing. The destination checks
   the size and renames the partial into place, or deletes it. The phone
   polls the job over SSH and the partial file's size over SFTP for progress.
   - Not `rsync`: it has to be on both machines, macOS ships an old one (or
     openrsync), and how it quotes remote paths changed in 3.2.4. A plain ssh
     pipe behaves the same everywhere. rsync would add resuming; worth
     revisiting with the transfer queue.
   - Not `nohup`: on macOS it fails over SSH ("can't detach from console").
   - The file's path on the source: an SFTP place's path as is; for a share,
     `SMBShare.localPath` plus the path inside it. When that isn't set, the
     machine is asked (macOS `sharing -l`, Samba `testparm`/usershares, or the
     home folder for a Mac's user share) and the answer is saved. It can also
     be typed in under the share in the machine form.
   - Signing in: the source uses its own keys, or
     `~/.ssh/unibrow_transfers_ed25519`. If it can't sign in, Copy To offers to
     create that key on the source and add it to the destination's
     `~/.ssh/authorized_keys` (both over the SSH logins the app already has).
     First contact accepts the destination's host key (`accept-new`).
   - Falls back to (1) whenever direct can't work, after saying why.
   - The same machine on both ends is a plain `cp` through a partial file.
   - Folders go directly only: `tar` on the source (with `COPYFILE_DISABLE`
     so macOS adds no `._` files) piped into `tar` on the destination,
     unpacked into a hidden partial folder, size-checked against the total
     of the source's files, then moved into place. Replace deletes what was
     there first; without it, a name that's taken stops the copy (`mv` would
     otherwise nest it inside). Copying a folder into itself is refused,
     comparing real paths. Cancel stops the job's whole process tree, since
     `tar` and `ssh` are grandchildren in the pipeline.
3. Later still: a transfer queue that keeps progress across screens, folders
   through the phone, resume.

## Migration

Built in `unibrow/Machines/MachineMigration.swift` and
`MachinesStore.migrateIfNeeded`. It runs once at launch, from step 3 on.

- Addresses are matched after trimming, lowercasing and removing `smb://`,
  `ssh://`, `sftp://` and trailing slashes.
- Files connections with the same address and username become one machine
  with several shares. If two of them have different saved passwords, one is
  out of date, so they stay separate machines rather than guessing.
- A Terminal connection joins the machine with its address that has no SSH
  yet; otherwise it becomes its own machine (e.g. a second login as root).
- Naming: the Terminal name if there is one (it named the computer), else the
  Files name for a single share, else the address. Each share keeps its old
  Files name as a label when that says something new. Icon: the Terminal one
  if set, else the Files one.
- Share IDs are the old Files connection IDs, so cached thumbnails stay valid.
- Machine IDs reuse an old connection ID (the SSH one if any, else the first
  share's), so restoring a pre-machines backup twice, or onto a device that
  already migrated, adds nothing twice.
- If the old saved data can't be read, migration doesn't run and isn't marked
  done, rather than finishing with connections missing.
- Backups are version 2 (machines). Version 1 backups still restore, merged
  the same way.
- Passwords are copied to `machine|<id>|smb` and `machine|<id>|ssh` and read
  back to check. The old items (`host|share|username`, `ssh|<id>`) stay as a
  fallback: if a machine's own item is missing, the old one is used and copied
  over. An old item is removed when the machine gets a new password, turns the
  service off or is deleted (unless another machine still points at it).
- The old UserDefaults keys are left untouched, so a rollback still works.
- `machines_migration_v1_done` is set only after the machines are saved and
  read back.

## Order of work

1. ✓ Shared `RemoteFileSystem` layer (SMB + SFTP), with Files browsing on top.
   `unibrow/RemoteFiles/`: browsing, thumbnails, both players and Copy To's
   SFTP listing all go through it.
2. ✓ Machine model, storage, Keychain re-keying and migration.
   `unibrow/Machines/`.
3. ✓ Machines tab (with reachability status) plus the machine form. Files and
   Terminal read from it; machines are added only in the Machines tab.
   Migration on; backups are version 2.
4. ✓ Files shows each machine's places: its SMB shares, then its SSH home
   folder over SFTP (or the SSH "Files Start In" folder). One place opens
   straight in.
5. ✓ Terminal, Files and Copy To share one SSH connection per machine.
6. ✓ Direct transfers (an ssh pipe run on the source machine; see Transfers).
   Doesn't need step 7: machines on the same home network reach each other
   at the address they already have.
7. Multiple addresses with automatic choice (e.g. home and Tailscale). Direct
   transfers then pick whichever address the source machine can reach.

## Open questions

- SSH keys: generate on the phone and show the public key to copy, or import?
- How to pick an address: a quick TCP check on each in order, or follow the
  current network (home Wi-Fi vs not)?
