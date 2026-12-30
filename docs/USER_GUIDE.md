# Using Loopsmith

[Installation](../README.md#installation) · [Export settings](EXPORT_SETTINGS.md) · [Build from source](DEVELOPMENT.md)

## Open and trim a clip

1. Choose **Open Video…** (⌘O) or drop a video into the window. Supported codecs are those readable by the installed AVFoundation/QuickTime stack. A file whose frames cannot be decoded is rejected when it is opened, and a playback failure is reported.
2. Scrub the timeline and set start/end times using the green **S** and red **E** markers or **Set Start / Set End**. Hover over either marker or the playhead to see its frame number. The tooltip follows as you drag. The initial selection covers the full video, from the first frame to the clip boundary. Click the timeline to seek to the nearest frame. Pausing moves the playhead to the start of the frame on screen, and the previous/next controls step one raster frame at a time. Start marks the first frame of the source selection, snaps to a frame start, and stops at End. Dragging **E** or pressing **Set End** normally snaps End to the nearest Frame step tick measured from Start. To select the clip boundary even when it is off-grid, drag **E** all the way right. End stays fixed when Start or Frame step changes. **Go to End** shows the frame at the marker, or the final raster frame at the clip boundary. Pressing **Set End** on that final frame preserves an existing clip boundary.

   Below the timeline, the buttons run from **Set Start** (green S) through **Go to Start**, **Previous frame**, **Play/Pause**, **Next frame**, **Go to End**, and **Set End** (red E). Hold the pointer over a button for one second to see its action.

   **Zoom to Selection** (the magnifying glass) fits a short selection with space on either side. To pan, scroll horizontally or drag the gray thumb below the track. During playback or frame stepping, the timeline scrolls when the playhead leaves the visible range and keeps your zoom level. After panning, the magnifying glass first fits the selection again. Click it once more to show the full video. Only the magnifying glass changes timeline zoom. When the markers are close together, their handles spread apart while their stems stay at the exact frames.

   To inspect the picture, use **View → Zoom In** (⌘+ or ⌘=), **Zoom Out** (⌘−), and **Reset Zoom** (⌘0). Zoom goes from fit to 16× in 25% steps, with a final step to the limit. Drag the magnified video to pan. With **Crop** on, drag the shaded area to pan. If the crop covers the entire source, drag anywhere away from the handles. You can also ⌘-drag anywhere to pan when the shaded area is out of view. Preview zoom leaves the timeline and exported image unchanged. Opening another clip resets the view.

![A short selection on a zoomed timeline with the playhead at frame 31](images/zoom.png)

### How frame timing works

Loopsmith reads the source frame timestamps and places the controls on a regular frame grid, or raster. The grid uses the frame duration for constant-rate footage and the most common duration for variable-rate footage. A held picture can span several raster frames. Near the clip boundary, Loopsmith keeps a final sample backed by a new picture even when the remaining duration is only a fraction of a frame. If the clip has an empty lead-in before the first video frame, the selection and playhead stop at that first frame.

Exports use the picture shown at each sample time, based on the source frame timestamps. Some files round frame times to their clock's ticks (30 fps on a millisecond clock stores 33, 67, 100 ms), so a frame can start up to one tick after its place on the regular grid. When Start is on or within a tick of a frame's start, later samples aim up to just under one tick late, so a same-rate export still takes every frame once instead of repeating one and skipping the next. A sample never takes a frame that starts a full tick or more after it, and files whose frame times fit their clock exactly get no allowance.

## Crop and resize

![A square crop over the sunset, with WebP export controls](images/crop.png)

3. Use the **Crop** controls below the timeline. Click the button label to start or finish editing while the video keeps playing. The button turns blue while editing. Use its arrow to switch between Crop and Canvas. Use the arrows beside **X, Y, W, H** to adjust the crop one pixel at a time. Enter exact source-pixel values (pixels of the displayed frame: rotation and any non-square pixel aspect are applied, so a 720 × 480 anamorphic file can show as 872 × 480), or turn on **Crop** and drag any of the eight handles to resize the rectangle. Drag from the center to move even a small rectangle. It moves by whole source pixels and keeps its exported size. At fit, dragging outside the rectangle does nothing. Editing crop values or choosing a ratio turns the toggle on. Turn it off to see the cropped output, which shows exactly the source pixels the export uses.
   - The ratio menu (lock icon) offers **Free**, **Lock current ratio**, **Original**, common ratios (1:1, 4:3, 3:2, 16:9 and their portrait forms), and an **iPad** submenu of device display ratios. Choosing a ratio fits the crop around its center on the source pixel grid. Dragging with a ratio locked rounds the longer side first and derives the other side to the nearest pixel. Squares stay exactly square. Numeric edits derive the other dimension from the value you enter. **Free** only unlocks.
   - **Reset** (circular arrow) asks for confirmation. Reset restores the full frame without interrupting playback. A retained lock becomes **Original**.
   - The **→** button copies the full canvas size (the crop size when there are no margins) to the output dimensions, scaling down proportionally only if needed to stay within 4096 pixels.
4. Set output dimensions (or use the 320 / 480 / 640 width presets) and choose **Frame step** to control the sampling rate. With the output lock on, dimensions follow the canvas proportions, and both sides scale down together if one would exceed 4096 pixels; turn the lock off to stretch to custom dimensions.

For numeric fields, Return, Tab or clicking away applies a change. Escape discards the pending edit. Leaving a field unchanged preserves its value even if another export format has a lower limit.

## Canvas

Use the arrow beside **Crop** to choose **Canvas**. The same fields now control the space around the cropped video. **W** and **H** set the full canvas size in source pixels. The canvas always contains the entire crop. Layout dimensions can reach 16,384 pixels per side, or the longest side of the crop if larger. Export dimensions remain limited to 4096 pixels per side. Drag an orange handle to resize the canvas, or use the ratio menu to fit the smallest canvas of that shape around the crop. **Lock current ratio** keeps the current size and proportions until you resize.

**X** and **Y** measure the video’s distance from the left and top edges. Numeric resizing centers the video by default. Drag the video to move it, with snapping at the edges and center. Use **Canvas Settings…** in the same menu to choose a solid background color and one of nine alignments. While zoomed in, ⌘-drag to pan.

For example, to add a caption below a 1280 × 720 video, set the canvas height to 960, align the video to the top center, then click **Canvas** to finish editing. Open **Overlays** and drag the caption into the 240-pixel bottom margin. Overlay positions and sizes are relative to the whole canvas. Filters affect only the video. Export grayscale and palette settings affect everything.

After you finish editing, a thin gray line separates the canvas from unused dark gray space in the viewer. This guide appears only when the canvas has margins and stays out of exports.

To revise the crop, switch back to **Crop**. The editor shows the original source for trimming. The canvas expands if the new crop needs more room. If the locked ratio can no longer fit within the layout limit, the ratio switches to Free. **Reset Canvas** removes the margins and restores the default black background without changing the crop. Opening a new video clears the canvas settings.

## Filters

Open the **Filters** tab in the sidebar and choose **Add Filter**, or choose an effect from the **Filters** menu. Hover over a filter’s title or checkbox to see what it does. The video updates while playing and while paused. All nine **Light & Color** adjustments start at neutral settings. Adjust a slider or color to see a change. The tick below each slider marks its default value.

The stack runs from top to bottom. Repeated filters are numbered in stack order, including disabled filters. For example, the second Gaussian Blur appears as **Gaussian Blur (2)**. Use the arrows to change the order, uncheck an effect to bypass it, or use the circular arrow to restore its original values. The trash button removes one effect. **Remove All Filters** clears the stack. Switching back to **Export** keeps the stack active. Opening another video clears it. The original file stays untouched.

| Group | Filters |
| --- | --- |
| Light & Color | Color Controls, Exposure, Shadows & Highlights, Gamma, Tone Curve, Temperature & Tint, White Point, Hue, Vibrance |
| Color Effects | Invert, Monochrome, Sepia, False Color, Posterize, Thermal, X-Ray, Maximum Channel, Minimum Channel |
| Blur | Gaussian Blur, Box Blur, Disc Blur, Bokeh Blur, Motion Blur, Zoom Blur |
| Detail & Noise | Sharpen, Unsharp Mask, Noise Reduction, Median Filter |
| Lighting | Bloom, Gloom, Vignette |
| Halftone | CMYK Halftone, Dot Screen, Line Screen, Hatched Screen, Circular Screen |
| Pixel & Mosaic | Pixelate, Hexagonal Pixelate, Crystallize, Pointillize |
| Drawing & Edges | Comic, Line Drawing, Edge Work, Edges |
| Distortion | Bump, Pinch, Twirl, Vortex, Light Tunnel |
| Photo Looks | Chrome, Fade, Instant, Mono, Noir, Process, Tonal, Transfer |

Effects run on the cropped picture at the chosen output size. Pixel-based radii and halftone widths use output pixels. Distortion effects are centered on the video and use a radius expressed as a percentage of its shorter side, excluding canvas margins. Tone Curve starts with Shadows at 0.25, Midtones at 0.5 and Highlights at 0.75. Lower Shadows and raise Highlights to increase contrast. Black and white endpoints stay fixed. Line Drawing places black ink on white. Edge Work draws broad white contours on black. During crop adjustment the area outside the rectangle shows the original image. The editor previews filters before export-only grayscale, palette reduction, dithering and compression. Use **Export Preview** to inspect the encoded result.

Exports use 8-bit sRGB. HDR footage can look brighter or show different highlight detail in the editor because macOS handles HDR playback separately. On macOS 15 and later, the editor uses a 10-bit opening frame for PQ and HLG loops when available. On macOS 14, the first picture at a loop boundary can briefly change brightness. Check **Export Preview** for the final colors.

Bokeh Blur can slow playback at larger sizes. Export renders each requested sample independently of the player. **Edge Work** can produce substantially different contours in the editor and the exported animation. Use **Export Preview** to check the final result before saving.

## Overlays

Open **Overlays → Add Overlay** to add text, an emoji, a shape or a local image. Images keep transparency. Text and stickers are editable, including font, color, outline and shadow. Color emoji keep their own colors.

- Choose **Image…** to import a still image or an animated GIF, APNG or WebP. Animated layers repeat from their start time until their end time, regardless of the file’s loop count. Scrub to see the artwork at any source frame. Reverse and Palindrome exports retrace the same animation. A larger **Frame step** can skip short animation frames.
- Turn off **Animate** to hold the first frame. Turn it back on to see the frame at the current video time. Duplicates can have different start times and Animate settings.
- Select a row or click a layer on the video. Drag it to move, drag a corner to resize, or drag the circle to rotate. Double-click text to edit it. **Center** brings the layer back to the middle. When zoomed, drag empty space or hold ⌘ and drag to pan. Finish editing Crop or Canvas to use the overlay handles.
- The top row is in front. Use the arrows to change the order, the checkbox to hide a layer, and the duplicate or trash buttons to make a copy or delete it. Blend mode and opacity apply to the selected layer.
- New layers follow the selection. **Set start** and **Set end** pin the respective boundary to the current source frame. Both frames are included. The end readout shows the time just after the last included frame. **Use selection** reconnects both boundaries to the markers. If the inspector says **Not visible at this frame**, move the playhead inside the layer’s range to show its handles.
- Fades use milliseconds of source video. A fade-in starts fully transparent. Reversing the animation also reverses fades, and a palindrome retraces them. Frame step can skip short overlays.

The stack can hold 128 MiB of decoded artwork. All frames count, even when **Animate** is off or the layer is hidden. To fit a large animation, reduce its pixel dimensions or frame count before importing. Resizing a layer on the canvas leaves its decoded size unchanged. Duplicates share their artwork. Still images are scaled down to fit within 4096 pixels per side. Animated images must already fit that size and have at most 15,000 frames. **Cancel Import** stops after the current frame and leaves your existing layers intact.

Layers stay visible on every tab. GIF, APNG and WebP apply them after crop, scaling and filters, before grayscale or palette reduction. Editing handles never appear in the export. Opening another video clears the layers.

## Export and preview

5. Select the **Export** tab. Choose **GIF**, **WebP**, or **APNG** in the right panel, adjust its settings, then choose **Export…** and a destination. APNG uses the `.png` extension. The completed file opens in **Export Preview**, which floats above the editor while you work. Switching to another app temporarily hides the preview. It reappears when you return to Loopsmith. Close it with **Done** or press ⌘W while the preview is active. The main window lets you reopen it with **Preview** or reveal the file with **Show in Finder**. If the APNG or WebP encoder saves a still image instead of an animation, the save status and preview say so. Still images do not contain the requested frame timing or looping.

## Playback and navigation

Preview and exported animations have no audio. Outside text fields, Space toggles playback. Play starts at the current frame and runs at the original rate. From before Start, playback continues through the selection and loops back to Start at the end of the range. If you start on a hollow End tick or beyond the selection, playback finishes the video once and then loops the selection. A solid End tick belongs to the selection, so playback includes that frame before wrapping. The native player uses AVPlayerLooper to wrap without a seek. Playback cuts follow nearby presentation timestamps when the source clock rounds them. Cuts inside held pictures stay on the raster.

Use Left/Right arrows, the previous/next frame buttons, or the timeline to navigate. Dragging the playhead or stepping pauses playback. Hold an arrow key to step repeatedly. When you scrub or step quickly in either direction, the counter updates immediately. The preview finishes decoding the current request and then jumps to the latest requested frame. While editing a text field, arrows navigate its text. Space inserts a space in a caption.

The readout below playback counts source frames and time from Start (frame 1 at 0.00 s). Before Start, both values are negative. Beyond the selection, the counter continues past the totals. Totals include a solid End frame and exclude a hollow boundary. Frame step, export speed and loop delay do not change this readout. Timeline tooltips keep absolute frame numbers. If the source fails during playback, Loopsmith stops and reports the error without losing your trim settings. The animation preview displays the encoded result. The loaded filename appears in the title bar; Open and Export are in the bottom bar.

## Loop and timing controls

Start and end controls flank the playback buttons below the timeline, beside crop and output size controls. The right sidebar scrolls when needed and includes these controls for all three formats:

- **Frame step** exports every Nth raster frame from Start. The default targets 15 fps. Increasing the step reduces the sampling rate down to about 1 fps. For sources above 240 fps, choose a step that brings the sampling rate to 240 fps or below. Sampling is by time on the raster, so on variable-rate footage a long frame keeps its duration. The timeline marks the sampled frames when there is room to draw the ticks. A hollow End tick marks an export boundary.
- **Loop type** is Normal, Reverse, or Palindrome. Repeating Normal and Reverse use the samples before the End tick. Reverse plays those samples backward. Palindrome turns around on the last sample and repeats without duplicating either endpoint. For Palindrome and single plays, the frame at End is included when it falls on a Frame step tick. A single palindrome returns to Start. The clip end is always available as an exclusive boundary, even when it falls between Frame step ticks. Setting End on Start exports just the Start frame. When End falls between ticks, the summary reports a shorter seam for repeating Normal or Reverse loops, including partial frames at the clip boundary. For other modes it reports the actual endpoint.
- **Loop count**: 0 means forever, 1 plays once, and larger values specify total plays (up to 65,535). Loopsmith translates this into each format's loop metadata. Automatic GIF is limited to 32,767 plays, because ImageIO writes no loop metadata for larger totals.
- **Loop delay**: milliseconds added to the final output frame, holding it before a restart (or before stopping on a single play). GIF rounds the added delay to the nearest 10 ms, with ties rounded up.
- **Frame timing** uses a full Frame step interval for every output frame, adjusted by Speed and rounded to the format's timing precision. Loop delay adds a hold to the final frame.
- **Speed**: 12.5–800% on a logarithmic slider with 100% at the center and a tick at each doubling; adjusts frame timing without changing which frames are exported. Loop delay is unaffected. Browsers stretch frames of 10 ms or less to 100 ms, so each format has a shortest delay it plays as written: 20 ms for GIF (which stores hundredths of a second) and 11 ms for WebP and APNG. Faster frames are held at that minimum, and a note below the slider says so and gives the speed the animation actually plays at (for example 333% when 800% asks for 8 ms GIF frames); a larger frame step plays faster. GIF timing rounds to 10 ms, WebP/APNG to 1 ms.

The summary shows output frames and encoded duration **per play**, including the final pause. When the settings cannot be exported, it says why instead (for example, the trim range, the frame limit, or the memory limit below). Source preview stays forward-only at the source speed; the exported preview shows the actual timing and loop type.

See [Export settings](EXPORT_SETTINGS.md) for grayscale, format choices and file size controls.
