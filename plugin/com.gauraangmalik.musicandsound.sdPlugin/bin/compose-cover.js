// compose-cover.js — Playlist Cycle plugin (JavaScript for Automation)
//
// Usage: osascript -l JavaScript compose-cover.js <out.jpg> <size px> <img1> [img2 img3 img4]
//
// Builds a square playlist cover the way Music does for playlists without
// custom artwork: with 4 images, a 2x2 grid (1 2 / 3 4); otherwise the first
// image on its own. Each image is centre-cropped to a square. Output is a
// JPEG of exactly <size> x <size> pixels. Uses only AppKit; no dependencies.

ObjC.import('AppKit');

function run(argv) {
  const out = argv[0];
  const size = parseInt(argv[1], 10);
  const inputs = argv.slice(2);
  if (!out || !(size > 0) || inputs.length === 0) {
    throw new Error('usage: compose-cover.js <out.jpg> <size> <img1> [img2 img3 img4]');
  }

  const images = [];
  for (const p of inputs) {
    const img = $.NSImage.alloc.initWithContentsOfFile(p);
    if (img && !img.isNil()) images.push(img);
  }
  if (images.length === 0) throw new Error('no readable images');

  const grid = images.length >= 4;
  const cell = grid ? size / 2 : size;
  const tiles = grid ? images.slice(0, 4) : [images[0]];

  // Explicit pixel-sized bitmap so the result is <size> px regardless of
  // the display's backing scale.
  const rep = $.NSBitmapImageRep.alloc
    .initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
      null, size, size, 8, 4, true, false, $.NSDeviceRGBColorSpace, 0, 0);
  rep.setSize($.NSMakeSize(size, size));

  // Class-level setters must be called as methods in JXA (assignment is a no-op).
  const ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.saveGraphicsState;
  $.NSGraphicsContext.setCurrentContext(ctx);
  ctx.setImageInterpolation($.NSImageInterpolationHigh);

  $.NSColor.blackColor.setFill;
  $.NSRectFill($.NSMakeRect(0, 0, size, size));

  tiles.forEach((img, i) => {
    // AppKit's origin is bottom-left: tiles 1-2 go on the top row.
    const x = grid ? (i % 2) * cell : 0;
    const y = grid ? (i < 2 ? cell : 0) : 0;
    const w = img.size.width;
    const h = img.size.height;
    const side = Math.min(w, h);
    const src = $.NSMakeRect((w - side) / 2, (h - side) / 2, side, side); // centre square
    img.drawInRectFromRectOperationFraction($.NSMakeRect(x, y, cell, cell), src, $.NSCompositingOperationCopy, 1.0);
  });

  ctx.flushGraphics;
  $.NSGraphicsContext.restoreGraphicsState;

  const props = $.NSDictionary.dictionaryWithObjectForKey($(0.9), $.NSImageCompressionFactor);
  const data = rep.representationUsingTypeProperties($.NSBitmapImageFileTypeJPEG, props);
  if (!data || data.isNil() || !data.writeToFileAtomically(out, true)) {
    throw new Error('could not write ' + out);
  }
  return `${tiles.length === 4 ? 'grid' : 'single'} ${size}px -> ${out}`;
}
