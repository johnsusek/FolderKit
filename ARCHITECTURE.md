# FolderKit architecture

FolderKit has two views: the Quick Look popover and `FolderIconItemView`, an icon grid cell. Your app draws the list, grid or outline from `DirectoryEntry` values and calls the file actions from its menus and drag handlers.

## Isolation

The target uses `.defaultIsolation(MainActor.self)`. Anything that runs off the main actor is marked `nonisolated`. That covers `DirectoryEntry`, `FolderWatcher`, `ManualSortOrder` and `SecurityScopedURLAccess`, plus the sort enums and the drop fact types.

## Listing

`DirectoryEntry.enumerate(directory:order:showsHiddenFiles:isCancelled:)` blocks, so call it from a worker. It checks `isCancelled` between items and returns an empty array once cancelled. `DirectoryEntry.make(from:)` reads one item; if a metadata read fails, you still get an entry with that field missing.

A `ListingOrder` is a sort order with its direction and a folders-first flag. `FileSortOrder.manual` uses the order saved through `ManualSortOrder` in `UserDefaults.standard`, per folder path. Items missing from the saved order come after it, oldest added first.

`isVisuallyEqual(to:)` compares only the metadata a row draws, so a refresh that finds nothing new can skip the reload.

## Watching

`FolderWatcher.changes(in:)` returns an `AsyncStream<Void>`. It yields once when the stream starts and again for each batch of changes to the folder's direct entries. At most one change waits in the buffer. List the folder again on each element; when the loop ends, the FSEvents stream is released.

## File actions

`FileOperations.run(retaining:_:completion:)` runs blocking work on one serial queue and calls back on the main actor. `transfer`, `replaceFile`, `createAlias`, `duplicate` and `archive` must run off the main queue (they assert it) and go through `NSFileCoordinator`.

`FolderItemRenamer.rename(sourceURL:newName:access:showError:)` rejects names with `/` or `:`, moves the item and gives the new name its old manual-order position.

Create one `FileDropController` per drop target. Pass the folder under the pointer to `validateDrop(_:on:)` and `acceptDrop(_:on:)`, or nil to refuse the drop. The controller probes sources and destination on the file queue, then checks them again before each item moves.

Errors come back through a `showError` closure along with a `FileAction`. Its `failureTitle(names:)` gives a localized alert title, and the app shows the alert.

## Notifications

FolderKit posts these on the main actor, so an app can update anything it keys by path, such as pins or caches:

- `FileOperations.itemsRemoved` has the removed `[URL]` as its object. FolderKit posts it after a moving drop; apps post it through `FileOperations.didRemove(_:)` after their own trash or move.
- `FileOperations.itemsMoved` has a `[URL: URL]` of old to new locations as its object. FolderKit posts it after a rename or a moving drop.

## Sandboxing

File actions take an optional `SecurityScopedURLAccess`, which holds a security scope from a bookmark until the work finishes. Apps outside the sandbox pass nil.

## Icon grid cell

`FolderIconItemView` draws one item as Finder's icon view does: the icon fitted in a square, keeping its shape, over its name in one or two lines laid out by `GridLabelLayout`. Wrap it in your own `NSCollectionViewItem` and size the item with `FolderIconViewSettings.itemWidth` and `itemHeight`.

Set `mark` for the highlight and selection. `FolderGridSelectionStyle.icon` puts a gray backdrop behind the icon and the accent color behind a selected name; `.grid` darkens the highlighted icon as the Dock does. With `isEmphasized` false, a selected name sits on gray, as in a listing that is not first responder. The view sets no accessibility label or role, so the app sets them after `configure`.

`DragImageComponents` builds Finder's drag image from the cell's `draggingImageComponents`.

## Strings

User-facing strings are in `Sources/FolderKit/Resources/Localizable.xcstrings` and load with `bundle: .module`.
