# Changelog

## Unreleased

### New feature
- The widget can be translated, and a Simplified Chinese translation is included. (#8, thanks da-ai-xian-zun)

### Fixed
- The Markdown and iCalendar exports no longer overwrite a file that KDoit did not export; an error names the file instead.
- A tasks file that cannot be read as a task list is no longer overwritten with the widget's copy. If the widget has no tasks and a good `.bak` exists, it is restored from that, and a copy of the damaged file is kept.
- A JSON file whose entries look like tasks is treated as a tasks file; a timestamped copy of it is now made before the first write after changing the path.
- Edits and deletions are no longer undone when another machine's clock runs ahead.
- With live sync on, a task deleted on another machine while this one was off no longer comes back at startup.
- A second machine no longer adds another set of sample tasks: untouched samples are removed when the tasks file already has tasks, and edited ones are kept.
- Saving keeps the permissions of the tasks file.
- Task titles and categories are shown as plain text. Before, HTML tags in a title were rendered and could load an image.
- The iCalendar file is updated when the last task with a due date is deleted or loses its date.
- Markdown import keeps the title, priority and due date of a task with a # in its title.
- A deleted task that is brought back by a Markdown import is no longer removed again by the next sync.
- The date dialog shows the year without digit grouping.

### Faster
- Sorting and first load no longer freeze the widget on large lists.

## 1.2.0

### New feature
- New setting to choose the color of the sublist count (for example 2/5). By default it keeps the theme accent color.

### Fixed
- In thin panels the widget now shows an icon that opens the full list in a popup, instead of a cut-off title bar. The full list is still embedded on the desktop and in panels large enough to fit it.
- A tasks file with unexpected values (for example a number as a title, or an empty sublist entry) no longer causes tasks to be skipped and then removed on the next save.
- "Delete selected" can no longer remove tasks other than the ones selected after tasks were added, imported or filtered.
- An open sublist now refreshes correctly after a sync.
- Today, Tomorrow and overdue labels now update at midnight.
- Markdown import reads the same file the export writes.
- The iCalendar export now ends with a proper line ending.
- The settings page scrolls, uses standard desktop controls, and lets the storage path, Markdown path and title be cleared.
- Removed the binding loop warnings the widget logged on every start.

### Faster
- Large lists open and filter much faster: filtering 300 tasks went from about 1.3 s to 70 ms.
- Each task row is about 5 times cheaper to build, since its menus and dialogs are created only when used.
- Saving is about 6 times faster, and the tasks file is no longer rewritten when nothing changed, so sync tools don't re-download it.

## 1.1.0

### New feature
- The widget background can now be switched on or off from desktop edit mode, using the standard Plasma background toggle. The default look is unchanged. (#7)

### Fixed
- Text fields now accept typing when the widget is placed in a panel on Wayland. Before, keystrokes in the add-task, filter and rename fields went to the previously focused window. Desktop behaviour is unchanged. (#4)

## 1.0.1

### Fixed
- Sample tasks can no longer overwrite saved tasks, even if the tasks file is missing, empty or unreadable at startup.
- Large task lists (roughly 300 tasks or 90 KB and up) keep saving. Before, saving silently stopped at that size.
- A tasks file changed by another tool or widget is no longer overwritten without checking first.
- A backup (`tasks.json.bak`) and timestamped snapshots are kept before risky writes.
- Deletions sync only for tasks that were actually deleted.
- Save and read problems now show an error banner with a Retry button instead of failing silently.
- Applying settings no longer writes an old task list back.

## 1.0.0

Initial release: nested sublists, priorities, categories, due dates, drag-and-drop reorder, Markdown export (Obsidian Tasks compatible), iCalendar export, and UUID-based sync across machines.
