package ren.onekb.openuu

import android.view.PointerIcon as AndroidPointerIcon

internal fun isRemoteMacHost(remotePeerOs: String): Boolean {
    val normalized = remotePeerOs.trim().lowercase()
    return normalized.isEmpty() || normalized == "macos" || normalized == "darwin"
}

internal fun resolveRemotePointerIconType(cursorKind: String): Int = when (cursorKind.trim().lowercase()) {
    "ibeam", "text" -> AndroidPointerIcon.TYPE_TEXT
    "pointing_hand", "hand", "pointer" -> AndroidPointerIcon.TYPE_HAND
    "resize_lr", "resize_left", "resize_right" -> AndroidPointerIcon.TYPE_HORIZONTAL_DOUBLE_ARROW
    "resize_ud", "resize_up", "resize_down" -> AndroidPointerIcon.TYPE_VERTICAL_DOUBLE_ARROW
    "open_hand" -> AndroidPointerIcon.TYPE_GRAB
    "closed_hand" -> AndroidPointerIcon.TYPE_GRABBING
    "crosshair" -> AndroidPointerIcon.TYPE_CROSSHAIR
    else -> AndroidPointerIcon.TYPE_ARROW
}

/**
 * Translates Android physical keyboard modifier state to OpenUU wire modifiers.
 *
 * When controlling a macOS host from an Android tablet, the Android OS frequently reserves
 * Meta/Command chords (such as Meta+A for screenshot, Meta+H for Home, Meta+N for notifications).
 * Mapping Ctrl -> Command on macOS hosts lets users press Ctrl+A / Ctrl+C / Ctrl+V / etc.
 * reliably while keeping non-conflicting Meta/Command chords working as Command as well.
 */
internal fun resolveHardwareMacModifiers(
    shiftPressed: Boolean,
    ctrlPressed: Boolean,
    altPressed: Boolean,
    metaPressed: Boolean,
    mapCtrlToMacCommand: Boolean
): Int {
    var mods = 0
    if (shiftPressed) mods = mods or MacModifiers.SHIFT
    if (altPressed) mods = mods or MacModifiers.OPTION
    if (ctrlPressed) {
        mods = mods or if (mapCtrlToMacCommand) MacModifiers.COMMAND else MacModifiers.CONTROL
    }
    if (metaPressed) {
        mods = mods or MacModifiers.COMMAND
    }
    return mods
}

internal fun resolveContextMenuShortcut(menuId: Int, isMacHost: Boolean): Pair<Int, Int>? {
    val primaryMod = if (isMacHost) MacModifiers.COMMAND else MacModifiers.CONTROL
    return when (menuId) {
        android.R.id.selectAll -> MacKeyCodes.A to primaryMod
        android.R.id.copy -> MacKeyCodes.C to primaryMod
        android.R.id.cut -> MacKeyCodes.X to primaryMod
        android.R.id.paste, android.R.id.pasteAsPlainText -> MacKeyCodes.V to primaryMod
        android.R.id.undo -> MacKeyCodes.Z to primaryMod
        android.R.id.redo -> if (isMacHost) {
            MacKeyCodes.Z to (MacModifiers.COMMAND or MacModifiers.SHIFT)
        } else {
            MacKeyCodes.Y to MacModifiers.CONTROL
        }
        else -> null
    }
}
