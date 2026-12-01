# FolderKit

A Swift library for Mac apps that list and change folders the way Finder does. The code comes from the FolderPop menu bar app, where it handles everything below the panels, and now other apps can use it too.

## Features

- `DirectoryEntry` lists a folder using Finder's display names and kinds. It follows symbolic links and aliases without mounting disks or showing sign-in prompts, and it merges `/Applications` with `/System/Applications` as Finder does.
- Listings sort by name, kind, size or any of four dates, or by a manual order saved per folder.
- `FolderWatcher` reports changes to a folder from any process through FSEvents. Network shares don't report changes made on other computers, so it also polls them every 15 seconds.
- `FileThumbnailProvider` loads icons and Quick Look thumbnails into a cache capped at 64 MB.
- `FolderQuickLookController` shows a Quick Look preview in a popover.
- `FolderIconItemView` is a grid cell drawn like Finder's icon view, with its icon size, grid spacing and text size settings.
- `FileOperations` duplicates, compresses, makes aliases and moves items off the main thread. Copies get Finder's names ("name copy", "name 2").
- `FileDropController` handles drops on a folder. Modifier keys pick copy, move or alias; it asks before replacing anything, and refuses to continue if a file changed during that question.
- `DroppedContent` saves dropped text, pictures, links and contacts as clipping, `.webloc` and `.vcf` files.
- Strings are translated into 11 languages.

[ARCHITECTURE.md](ARCHITECTURE.md) covers the types and the notifications apps observe.

## Requirements

- macOS 15 or later
- Swift 6.2

## Install

```swift
.package(url: "https://github.com/johnsusek/FolderKit", exact: "0.2.0")
```

Then add `"FolderKit"` to your target's dependencies.

## Tests

```bash
swift test
```

One test fills a scratch APFS disk image, so it runs only when you ask for it:

```bash
FOLDERKIT_TEST_CROSS_VOLUME=1 swift test
```

## License

MIT
