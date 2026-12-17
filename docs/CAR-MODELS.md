# 3D car models

The Drive map shows two cars: **red** for the simulated position and **blue** for the real one.
Both use the car chosen in **Settings → Driving → Car**.

## Built-in cars

Sedan, hatchback, SUV, pickup, sports coupe and van. They are original, generic shapes, not any
manufacturer's design: each is a side profile (plain numbers in `Sources/GhostedCore/CarModels.swift`,
unit-tested) that `Sources/Ghosted/CarScene.swift` extrudes into SceneKit geometry and fits with
wheels, glass, a painted roof panel, lamps and a soft shadow. Nothing is bundled as a binary asset,
so there is no model licence to track.

## Your own model

Settings → Driving → Car → *Import a model…* accepts `.usdz`, `.scn`, `.dae` and `.obj` (up to
60 MB). The file is copied to Application Support/CarModels, scaled to car length and sat on the
road. Because the colour is part of the model, a red (simulated) or blue (real) ring is drawn around
it. Files differ in which end is the front, so *Turn model 90°* rotates it until the front points
up the screen. Swipe a model to remove it. Only import models you have the right to use.

## How it turns

`CarStage` is a small orthographic SceneKit scene. The car yaws to its heading relative to the map
and the camera tilts with the map's pitch (never fully overhead), so the car stays on the road as
the map rotates.

## Not yet verified

Nothing here has been run on a phone or simulator. CI type-checks the app layer against stubs and
builds it with Xcode; how the shapes look on screen is unchecked.
