# Performance

How Unibrow stays quick when everything it shows lives on another machine. The rule throughout: read straight from the machine, ask for as little as possible, and do the work off the main thread.

The app has a plain-language version of this page at Settings → About → Guides → How Unibrow Works → Performance (`unibrow/Features/Settings/PerformanceView.swift`). Keep the two in step.

---

## Browsing

- **Refresh in place.** The first listing of a folder shows a spinner. Coming back to it (from a subfolder, photo or video) refreshes the listing without clearing it, so the scroll position is kept. A failed refresh leaves the old listing up. (`SMBDirectoryView.loadDirectory`)
- **Status checks** (`MachineStatus.swift`) probe every service of every machine at once in a task group. Each probe is a bare TCP connect with a 3-second timeout; a "waiting" state (refused, no route) fails right away. The previous answer stays visible during a recheck.

## Thumbnails

`ThumbnailLoader`, `ThumbnailLoadLimiter`, `ThumbnailRenderer`, `ThumbnailEntry`.

- **Concurrency:** 3 slots (`ThumbnailLoader.connectionCount`). Over SMB each slot gets its own extra connection, because one AMSMB2 connection has one request in flight at a time; this keeps thumbnails off the connection browsing and playback use. A slot whose connection is still opening, or was refused, uses the main connection. SFTP handles requests in parallel on one connection, so it shares it.
- **Priority:** on-screen tiles are served before prefetches. A cancelled waiter (tile scrolled away) leaves the queue immediately, and a download under way is dropped too. A queued prefetch is promoted when its tile scrolls into view.
- **Prefetch:** the file list prefetches 10 items ahead and 5 behind, and the icon grid 12 and 6. The gallery grid warms 4 rows ahead and 2 behind. The list of other files under the gallery has no thumbnails, so it doesn't prefetch.
- **Photos:** for JPEGs over 128 KB, the first 128 KB is read first; if it holds an EXIF preview (`ExifThumbnail`), that shows at once while the rest downloads and the full image is downsampled. Other photos are read whole. Images over 50 MB are skipped.
- **Videos:** a frame about 1 s in. AVFoundation formats go through `RemoteAssetResourceLoader` (512 KB blocks, capped at 64 MB read per video); others go through VLC (`VLCFrameGrabber`) with 512 KB chunks and no read-ahead, sharing chunks between the parse and the grab.
- **Caching:** thumbnails are at most 480 px on the long side, decoded off the main thread, and written to an encrypted disk cache. Memory holds up to 128 MB (`NSCache`), and each entry is pinned only while a tile shows it.
- **Redraws:** each tile observes its own `ThumbnailEntry`, so a thumbnail arriving redraws one tile, not the folder.

## Full-screen photos

`ImageGalleryView`.

- Only the current photo and one either side are downloaded and kept. They load one after another, current first, then next, then previous, so the current photo doesn't share the connection. Photos outside that window are released, and their downloads cancelled.
- While a photo downloads, its grid thumbnail shows (if it's in memory), with a spinner after a second, and it can still be swiped past.
- Photos are decoded off the main thread, upright, at most 4096 px on the long side (a 12MP iPhone photo at full size).

## Video playback

- **Apple's player:** `RemoteAssetResourceLoader.Configuration.playback`, 1 MB blocks, the last 16 blocks kept (LRU), concurrent requests for the same block share one read. Data is handed to AVFoundation after each block so playback starts before a large range finishes.
- **VLC:** `RemoteFileInputStream`, 2 MB chunks with background read-ahead, ~16 MB kept around the read position, 30 s read timeout. Cancelling (closing the player) fails pending reads at once.
- Nothing is written to disk.

## Other files (Quick Look)

`FilePreviewDownload`.

- Quick Look needs a real file, so the whole file is downloaded first, in 1 MB chunks written straight to disk rather than held in memory. Progress shows as it goes, and Cancel stops it.
- A file with no known type is checked from its first 4 KB before the rest is downloaded, so one that isn't text costs at most one small read (files over 20 MB aren't checked).
- A file that would leave less than 200 MB free isn't downloaded.

## SSH

- **Picking an address** (`ReachableAddress`): a machine with several addresses has them all tried at once (3 s timeout), and the first in its list that answers is used. The answer is remembered until the network changes, and the status check finds it before you open the machine, so connecting usually doesn't wait. One address skips the check.
- **One connection per machine** (`SSHConnectionPool`) shared by terminal shells, SFTP, Copy To, quick actions and Get Info, each on its own channel. Quick actions run from Shortcuts open their own short connection. It closes 20 seconds after the last lease is released. A connection found dead (common after a network change) is retried once on a fresh connection. Connect timeout is 15 s.
- **SFTP reads** (`SFTPFileSystem`) are split into 64 KB pieces with 8 in flight per read (512 KB). Up to 16 recently read files stay open so block-by-block video reads don't reopen the file.
- **Terminal resize** is debounced by 0.12 s, so a burst of layout changes (keyboard animating) becomes one resize and one prompt redraw.
- **Quick actions** (`QuickActionRun`) start a shell on the shared connection, so there's no second login. The command is typed once the shell has been quiet for 0.15 s, or after 2.5 s at most, so a slow shell profile delays it as it would a terminal. The fresh shell for Open in Terminal starts after the command, while its output is already showing.

## Copying between machines

`FileTransfer`.

- **Direct:** when the source machine has SSH, it sends the file itself; the phone polls progress once a second. On the Mac it's a choice in the Copy To sheet (`DirectCopy`). Each file or folder chosen is a job of its own, and each job has the source sign in to the destination again, so it suits a few big things better than many small ones (which go quicker as one folder). How long that setting up takes hasn't been measured against real machines.
- **Through the phone:** reads 4 MB chunks, overlapping the next read with the current write; each chunk is written as 512 KB pieces in parallel, since SFTP waits for a reply to every write. The file goes to a hidden partial name and is renamed when complete.

## Known limits

- Everything is bound by the network to the machine.
- A full-screen photo is downloaded whole before it's sharp, so a very large one takes a moment.
- A file opened in Quick Look (documents, audio, HEIC, TIFF and RAW photos) is downloaded whole before it opens.
