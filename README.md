# File Shuttle

Cut and move files in Finder with a stack you can see and drag from Droppy’s notch.

## File Shuttle in Droppy

**Files waiting to move**

![File Shuttle’s collapsed stack in the Droppy notch, with three demo files and the source folder](docs/screenshots/file-shuttle-notch-stack.png)

**Expanded file list**

![File Shuttle’s expanded stack, showing the three demo files and their Finder icons](docs/screenshots/file-shuttle-expanded-list.png)

## Cut and paste in Finder

1. Select files in Finder and press **⌘X**. The notch opens and the files fly into it as a stack with a count. It stays open until you paste, drag the stack out or close it.
2. Open the folder they should go to and press **⌘V**. Finder moves them there and they fly back out of the notch.

Press **Esc** in Finder to cancel the cut and close the notch. The files stay where they are.

Click the stack or its chevron to see all held files and their Finder icons. The summary shows the source folder with its Finder icon. Scroll the list for larger cuts.

You can also open the shelf and drag the stack from the **File Shuttle** widget onto any folder. Copying something else, or clicking **Clear**, puts the stack away; nothing moves until you paste. ⌘X and ⌘V keep their normal meaning while you rename a file or type in Finder's search field.

## Settings

- Cut and paste files in Finder: on or off.
- Open the notch when files are cut: on or off.
- Flying files: the animation between Finder and the notch.

## Permissions

File Shuttle uses Droppy’s Accessibility access to handle ⌘X and ⌘V in Finder.

## Not for the Store

File Shuttle uses a keyboard event tap and a short-lived overlay window for the flying files. The Droplet Store allows both only as agreed exceptions, so this build is meant to be installed locally.

## Install locally

1. Download [File-Shuttle-2.2.0.zip](https://github.com/lukabirac/file-shuttle-droplet/releases/download/v2.2.0/File-Shuttle-2.2.0.zip) and unzip it.
2. In Droppy, go to **Settings → Store → Local Droplets** and drop in `Toolbelt.droplet`. The bundle retains its original name for compatibility and appears in Droppy as **File Shuttle**.
3. Approve the unsigned local build. For the Finder shortcuts, enable Accessibility for Droppy in **System Settings → Privacy & Security → Accessibility**, then enable **Cut and paste files in Finder** in File Shuttle’s settings if it is off.

Requires macOS 14 or later and a Droppy build with DroppyKit 1.27.0 or later (manifest minimum: Droppy 15.3). The download is universal for Apple silicon and Intel.

## Build from source

With the [DroppyKit CLI](https://gitlab.com/droppyformac1/droppykit) and a Swift 6.2 toolchain installed, run `droppykit build` at the repository root. The resulting bundle is `.build/Toolbelt.droplet`.

[MIT license](LICENSE).
