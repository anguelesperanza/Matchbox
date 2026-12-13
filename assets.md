# How Assets Work

This document exmplains how assets work for Matchbox.
It's important to remember that since Matchbox targets multiple systems
the asset system was designed to make sharing assets among targets easy, but also flexible


# The Structure

The project's asset folder should be structed like this (example uses PC and 3DS as an example):

assets
  images
  audio
  data
  pc
    images
    audio
    data
  3ds
    images
    audio
    data


`assets` holds all of the assets

`assets/images` holds all of the images for every target. Any image placed in here will render on the backend being built

`assets/images` holds all of the audio for every target. Any audio placed in here will play on the backend being built

`assets/pc/...` The pc folder will only load assets for the pc target

`assets/3ds/...` The 3ds folder will only load assets for the 3ds target

The `assets/pc/...` and `aasets/3ds/...` folders are useful if you need to have two varietions of the same file but for
different targets. For example: a higher resolution image on PC but a lower resolution image on 3DS.

You can either place the higher resolution on in the shared `assets/images` folder, or place it in the pc specific
`assets/pc/images/` and the lower resolution image in the `assets/3ds/images` folder and the build pipeline will pick
those up

The assset pipeline is structured this way to help prevent duplicate files, while also allowing for target specific files.


# How the asset pipeline finds files

Whether using `farlite` or the `build.bat [target]` file, both approaches work the same way.

The build pipeline will forst check the shared assets folders `assets/images/` and `assets/audio/` and build the assets
based on what's in there.

The pipeline will then check the target specific folder. If a file is present in there, it will run the build step
for that file the same as it would for the 3DS.

Files that should be replaced between targets should be named the same

For example:

Let's say we have an image `meme.png` that is 500x500. On PC that should be fine, but on 3DS that will be too much.
So we shring `meme.png` down to 32x32 so it works better on the 3DS.

The asset setup for this would look like either of two (both are correct approaches):

Approach 1
````
assets
  images
    meme.png => 500x500
  pc
    images
  3ds
    images
      meme.png => 32x32
````

Approach 2

````
assets
  images
  pc
    images
      meme.png => 500x500
  3ds
    images
      meme.png => 32x32
  
````

Notice how approach one puts `meme.png` in `aasets/images/` and approach two puts `meme.png` in `assets/pc/images/`
Both work as the build pipeline will start with the shared assets folder, then work it's way through the target specific folders


# How to load assets

Given the above approach to loading assets, to load an asset you just need to provide the filename for the asset you want to load,
and the call the correct procedure to load it.

Using textures as an example

`mb.load_texture("meme.png")` => Matchbox will take care of finding `meme.png` inside of the asset folders and grab the proper asset

The file can be in a subfolder: `mb.load_texture("meme.png")` finds `assets/images/sprites/meme.png`, and so does
`mb.load_texture("sprites/meme.png")`. Matchbox tries the name as a path first, then looks through the kind's folder
for a file whose path ends in the name. The rules are the same on every target:

- The target's folder (`assets/pc/images/`, `assets/3ds/images/`, ...) wins over the shared one, even when its copy
  is further down. The 3DS and Vita builds merge the two folders, so they also pack a list of the target's own files
  (`target_assets.txt`), which is how they tell the copies apart.
- Two files with the same name in one folder: the shorter path is used, with a warning naming both. Give more of the
  path (`"enemies/bat.png"`) to choose the other.
- The search through subfolders compares names exactly, letter case included. The first try, the name as a path, goes
  by the file system: PC and the Vita ignore case there, the 3DS does not, so spell names as the files are.


# Data files

`assets/data` holds the game's own files: text, JSON, CSV, anything. They are copied into the build exactly as they are
(`romfs:/data/` on the 3DS, `app0:/assets/data/` on the Vita, read in place on PC). As with images, a file in
`assets/<target>/data/` wins over the shared one, and subfolders are kept.

```odin
intro := mb.load_data_text("dialogue/intro.txt") // a missing file stops; load_data_text_checked returns ok = false
defer mb.destroy(intro)

bytes := mb.load_data_bytes("items.json")
defer mb.destroy(bytes)
json.unmarshal(bytes, &items)                     // JSON is the game's own call, as in `level`
```

Match each file name's spelling exactly. The 3DS is case sensitive where PC is not, so asking for `intro.txt` when the
file is `Intro.txt` works on PC and fails on the 3DS.
