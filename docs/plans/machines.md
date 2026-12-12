# Plan: Machines

Status: proposed, not started. "Send to…" (SMB → SFTP through the phone) is
being built first on top of the current separate Files and Terminal lists, and
is meant to carry over to this model unchanged.

## Why

Today one computer shows up twice: a Files (SMB) connection and a Terminal
(SSH) connection, each with its own address, login and icon, and nothing links
them. That causes:

- Duplicate setup and edits. Change the Mac's address or password and it has
  to be fixed in two places.
- "Send to…" lists SSH connections rather than computers.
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
└─ ssh: SSHService?             (SSH also gives SFTP)
     ├─ port, username, password/key (Keychain)
     └─ startFolder?            where SFTP browsing opens
```

Notes:

- A machine needs at least one service.
- `localPath` on a share is what makes direct transfers possible: a file at
  `share:/Movies/a.mkv` is `/Users/joey/Movies/a.mkv` on the machine itself.
  It's optional. Without it, transfers go through the phone.
- SMB and SSH logins are kept separate (they differ sometimes), with a "same as
  SSH" shortcut in the form.

## Tabs

| Tab | Shows |
|---|---|
| Machines (new) | All machines. Add/edit a machine and turn services on/off. |
| Files | Machines with SMB **or** SSH; open one to browse (SMB if present, else SFTP). A machine with several shares lists them first. |
| Terminal | Machines with SSH. |
| Settings | Unchanged. |

The **+** in Files and Terminal stays as a shortcut: it creates a machine with
that service already turned on.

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
- SFTP: wraps Citadel's `SFTPClient` (built in "Send to…").
- Transfers become "copy from one `RemoteFileSystem` to another", so SMB→SFTP,
  SFTP→SMB, SMB→SMB and SFTP→SFTP all work.

## Transfers

1. **Through the phone** (built first): read chunks from the source, write
   them to the destination. Works for any pair with no setup. Limited by the
   phone's Wi-Fi, and the app has to stay open (iOS gives ~30s in the
   background for this kind of connection).
2. **Direct** (later): when the source machine has SSH and the share's
   `localPath` is known, run `rsync`/`scp` *on the source machine* to the
   destination, inside `tmux` so it survives the app closing. Needs the source
   to be able to log in to the destination (SSH keys). Falls back to (1).
3. Later still: a transfer queue that keeps progress across screens, folder
   transfers, resume.

## Migration

- Group existing Files and Terminal connections into machines by matching
  address (case-insensitive, `smb://` stripped). Unmatched ones become their
  own machine.
- Keep names and icons. If an SMB and an SSH connection merge and their names
  differ, use the SSH name and keep the other as an alias in the share name.
- Move Keychain items carefully: SMB passwords are keyed by
  `host|share|username`, SSH by `ssh|<id>`. Re-key both to the machine and
  service (e.g. `machine|<id>|smb`), and delete the old items only after the
  new ones are confirmed saved.
- Keep the old UserDefaults keys for one release so a rollback still works.

## Order of work

1. Shared `RemoteFileSystem` layer (SMB + SFTP), with Files browsing on top.
2. Machine model, storage, Keychain re-keying and migration.
3. Machines tab plus the machine form. Files and Terminal read from it.
4. Files can browse SFTP-only machines.
5. Multiple addresses with automatic choice.
6. Direct `rsync` transfers.

## Open questions

- Should Machines be its own tab, or live at the top of Files/Terminal?
- SSH keys: generate on the phone and show the public key to copy, or import?
- How to pick an address: a quick TCP check on each in order, or follow the
  current network (home Wi-Fi vs not)?
