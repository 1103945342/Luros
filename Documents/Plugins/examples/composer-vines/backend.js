// Composer Vines — reference plugin for ctx.native.
// Grows a stroke-animated vine with leaves around the chat composer. The
// layers attach to ComposerView.layer, so they follow its layout (keyboard
// included) and never intercept touches.
'use strict';

function vineCommands(w, h) {
    // A sinusoidal stem hugging the composer's rounded rect, inset a little.
    const inset = 6;
    const x0 = inset, y0 = inset, x1 = w - inset, y1 = h - inset;
    const cmds = [{ op: 'moveTo', args: [x0, y0 + h * 0.5] }];
    const steps = 24;
    for (let i = 1; i <= steps; i++) {
        const t = i / steps;
        const x = x0 + (x1 - x0) * t;
        const y = y0 + h * 0.5 + Math.sin(t * Math.PI * 3) * (h * 0.32);
        const px = x0 + (x1 - x0) * (t - 0.5 / steps);
        const py = y0 + h * 0.5 + Math.sin((t - 0.5 / steps) * Math.PI * 3) * (h * 0.32);
        cmds.push({ op: 'quadTo', args: [px, py, x, y] });
    }
    return cmds;
}

function leafCommands(size) {
    return [
        { op: 'moveTo', args: [0, 0] },
        { op: 'quadTo', args: [size * 0.5, -size * 0.6, size, 0] },
        { op: 'quadTo', args: [size * 0.5, size * 0.6, 0, 0] },
        { op: 'close', args: [] },
    ];
}

async function grow(ctx) {
    const granted = await ctx.native.requestGrant();
    if (!granted) return;

    const found = await ctx.native.query({ className: 'ComposerView' }, { limit: 1 });
    const composer = found.views && found.views[0];
    if (!composer) return;
    const bounds = composer.bounds;

    const vine = await ctx.native.create({ class: 'CAShapeLayer' });
    await ctx.native.set(vine.handle, 'frame', bounds, 'rect');
    await ctx.native.set(vine.handle, 'path', { commands: vineCommands(bounds.w, bounds.h) }, 'path');
    await ctx.native.set(vine.handle, 'strokeColor', 'systemGreen', 'color');
    await ctx.native.set(vine.handle, 'fillColor', 'clear', 'color');
    await ctx.native.set(vine.handle, 'lineWidth', 2);
    await ctx.native.set(vine.handle, 'strokeEnd', 0);
    await ctx.native.add(composer.handle, vine.handle);
    await ctx.native.animate({ handle: vine.handle, keyPath: 'strokeEnd', from: 0, to: 1, duration: 1.6 });

    for (let i = 0; i < 6; i++) {
        const t = (i + 1) / 7;
        const x = bounds.w * t;
        const y = bounds.h * 0.5 + Math.sin(t * Math.PI * 3) * (bounds.h * 0.32);
        const leaf = await ctx.native.create({ class: 'CAShapeLayer' });
        await ctx.native.set(leaf.handle, 'frame', { x: x, y: y, w: 14, h: 14 }, 'rect');
        await ctx.native.set(leaf.handle, 'path', { commands: leafCommands(14) }, 'path');
        await ctx.native.set(leaf.handle, 'fillColor', 'systemGreen', 'color');
        await ctx.native.set(leaf.handle, 'opacity', 0);
        await ctx.native.add(composer.handle, leaf.handle);
        await ctx.native.animate({ handle: leaf.handle, keyPath: 'opacity', from: 0, to: 0.9, duration: 0.4 });
        await ctx.native.animate({
            handle: leaf.handle, keyPath: 'transform.scale',
            from: 0.2, to: 1, duration: 0.5,
        });
    }
}

module.exports = {
    activate(ctx) {
        grow(ctx).catch((e) => ctx.log('warn', 'vines: ' + e));
    },
    deactivate() {
        // Revoking/disabling restores injected layers automatically; nothing
        // persistent to clean here.
    },
};