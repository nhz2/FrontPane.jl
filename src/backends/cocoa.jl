# The Cocoa backend: macOS, through AppKit.
#
# AppKit is an Objective-C library, and this file talks to it the way compiled
# Objective-C does: by sending messages with `objc_msgSend` and by registering
# classes of its own with the Objective-C runtime, whose methods are Julia
# functions. Nothing here is compiled ahead of time by a C compiler.
#
# The structure and the order of the calls follow GLFW 3.4's Cocoa code
# (src/cocoa_init.m and src/cocoa_window.m), which is the most widely used
# implementation of the same job; comments name the GLFW function a piece
# corresponds to, and say so where this file deliberately does something else.
#
# macOS only accepts window and event calls on the process's main thread, so
# everything here except `_wake` runs there (see platform.jl). macOS 11 and
# later is assumed: nothing here checks whether a method exists.

const libobjc = "/usr/lib/libobjc.A.dylib"
const APPKIT = "/System/Library/Frameworks/AppKit.framework/AppKit"
const FOUNDATION = "/System/Library/Frameworks/Foundation.framework/Foundation"
const QUARTZ_CORE = "/System/Library/Frameworks/QuartzCore.framework/QuartzCore"
const CORE_GRAPHICS = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
const CORE_FOUNDATION = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"

# ---------------------------------------------------------------------------
# The Objective-C runtime.

# An Objective-C object, class or selector: all are pointers.
const id = Ptr{Cvoid}
const nil = C_NULL

# The C structures AppKit passes by value. `NSRect` is written flat, as four
# numbers, rather than as a point and a size: the memory is the same, and it
# leaves no doubt about how it is passed.
struct NSPoint
    x::Cdouble
    y::Cdouble
end
struct NSSize
    width::Cdouble
    height::Cdouble
end
struct NSRect
    x::Cdouble
    y::Cdouble
    width::Cdouble
    height::Cdouble
end
struct NSRange
    location::Culong
    length::Culong
end

const NSNotFound = Culong(typemax(Clong))
const EMPTY_RANGE = NSRange(NSNotFound, 0)

# Objective-C's BOOL is a C `bool` on ARM and a `signed char` on Intel, one
# byte either way. It is declared as a byte here, in both directions.
const BOOL = UInt8
const YES = BOOL(1)
const NO = BOOL(0)

_objc_selector(name::String) = ccall((:sel_registerName, libobjc), id, (Cstring,), name)
_objc_class(name::String) = ccall((:objc_getClass, libobjc), id, (Cstring,), name)

"""
    @msg ReturnType receiver "selector:name:" Type1 => value1 Type2 => value2

Send an Objective-C message: `[receiver selector:value1 name:value2]`.

Every argument is given with its C type, because `objc_msgSend` has to be
called exactly as the method it lands in was compiled: there is no
conversion on the way. A method that returns an `NSRect` is reached through
`objc_msgSend_stret` on Intel, where a structure of that size is returned
through memory; on ARM there is only `objc_msgSend`.
"""
macro msg(ret, receiver, selector, arguments...)
    selector isa String || error("@msg: the selector must be a string literal")
    count(==(':'), selector) == length(arguments) ||
        error("@msg: `", selector, "` takes ", count(==(':'), selector), " arguments, got ", length(arguments))
    types, values = Any[], Any[]
    for argument in arguments
        (Meta.isexpr(argument, :call, 3) && argument.args[1] === :(=>)) ||
            error("@msg: write each argument as `Type => value`, got `", argument, "`")
        push!(types, esc(argument.args[2]))
        push!(values, esc(argument.args[3]))
    end
    send = ret === :NSRect && Sys.ARCH === :x86_64 ? :objc_msgSend_stret : :objc_msgSend
    return :(ccall(($(QuoteNode(send)), libobjc), $(esc(ret)), (id, id, $(types...)),
                   $(esc(receiver)), _objc_selector($selector), $(values...)))
end

# Objects that are returned without the caller owning them are released when
# the enclosing autorelease pool ends. Compiled Objective-C has one around
# every pass of the event loop; so does every entry point here.
macro autoreleasepool(body)
    return quote
        local pool = ccall((:objc_autoreleasePoolPush, libobjc), Ptr{Cvoid}, ())
        try
            $(esc(body))
        finally
            ccall((:objc_autoreleasePoolPop, libobjc), Cvoid, (Ptr{Cvoid},), pool)
        end
    end
end

const NSUTF8StringEncoding = Culong(4)

# An NSString with the text of `text`, owned by the autorelease pool. Never
# nil: AppKit stops the program when it is handed nil where it wants a
# string, and Julia cannot catch that. A Julia string may hold bytes that are
# not UTF-8, which Cocoa refuses, so those are replaced first.
function _nsstring(text::String)
    valid = isvalid(text) ? text : String(map(c -> isvalid(c) ? c : '\ufffd', collect(text)))
    string = @msg id (@msg id _objc_class("NSString") "alloc") #=
        =# "initWithBytes:length:encoding:" Ptr{UInt8} => valid #=
        =# Culong => sizeof(valid) Culong => NSUTF8StringEncoding
    string == nil && return @msg id _objc_class("NSString") "string"
    return @msg id string "autorelease"
end

function _string(nsstring::id)
    nsstring == nil && return ""
    bytes = @msg Ptr{UInt8} nsstring "UTF8String"
    return bytes == C_NULL ? "" : unsafe_string(bytes)
end

# The value of a constant that a framework exports as a variable, such as
# `NSDefaultRunLoopMode`.
function _objc_constant(framework::String, name::Symbol)
    address = Libdl.dlsym(Libdl.dlopen(framework), name; throw_error = false)
    return address === nothing ? nil : unsafe_load(Ptr{id}(address))
end

# The letter the runtime uses for BOOL in a method's signature.
const BOOL_CODE = Sys.ARCH === :aarch64 ? "B" : "c"
const RECT_CODE = "{CGRect={CGPoint=dd}{CGSize=dd}}"
const POINT_CODE = "{CGPoint=dd}"
const RANGE_CODE = "{_NSRange=QQ}"

# A new class called `name`, or the one that already exists when a backend was
# started earlier in this process. Returns the class and whether it is new,
# in which case it needs its methods and then `_objc_register`.
function _objc_new_class(name::String, superclass::String)
    existing = _objc_class(name)
    existing != nil && return existing, false
    class = ccall((:objc_allocateClassPair, libobjc), id, (id, Cstring, Csize_t),
                  _objc_class(superclass), name, 0)
    class == nil && error("could not create the Objective-C class ", name)
    return class, true
end

# `signature` is the return type, `@:` for the receiver and the selector, then
# the arguments, in the runtime's type codes.
function _objc_add_method(class::id, selector::String, implementation::Ptr{Cvoid}, signature::String)
    added = ccall((:class_addMethod, libobjc), BOOL, (id, id, Ptr{Cvoid}, Cstring),
                  class, _objc_selector(selector), implementation, signature)
    added == NO && error("could not add the method ", selector)
    return
end

_objc_register(class::id) = ccall((:objc_registerClassPair, libobjc), Cvoid, (id,), class)

_objc_new(class::id) = @msg id (@msg id class "alloc") "init"
_objc_release(object::id) = object == nil ? nothing : (@msg Cvoid object "release")

# ---------------------------------------------------------------------------
# Constants of AppKit, from its headers.

const NSWindowStyleMaskTitled = Culong(1 << 0)
const NSWindowStyleMaskClosable = Culong(1 << 1)
const NSWindowStyleMaskMiniaturizable = Culong(1 << 2)
const NSWindowStyleMaskResizable = Culong(1 << 3)
const NSBackingStoreBuffered = Culong(2)
const NSWindowCollectionBehaviorManaged = Culong(1 << 2)
const NSWindowCollectionBehaviorFullScreenPrimary = Culong(1 << 7)
const NSWindowTabbingModeDisallowed = Clong(2)
const NSApplicationActivationPolicyRegular = Clong(0)
const NSApplicationActivationPolicyAccessory = Clong(1)
const NSTerminateCancel = Culong(0)
const NSWindowOcclusionStateVisible = Culong(1 << 1)
const NSDragOperationNone, NSDragOperationCopy, NSDragOperationGeneric = Culong(0), Culong(1), Culong(4)

const NSEventModifierFlagCapsLock = Culong(1 << 16)
const NSEventModifierFlagShift = Culong(1 << 17)
const NSEventModifierFlagControl = Culong(1 << 18)
const NSEventModifierFlagOption = Culong(1 << 19)
const NSEventModifierFlagCommand = Culong(1 << 20)
const NSEventModifierFlagDeviceIndependentFlagsMask = Culong(0xffff0000)
const NSEventTypeKeyUp = Culong(11)
const NSEventTypeApplicationDefined = Culong(15)
const NSEventMaskAny = typemax(Culong)

const NSTrackingMouseEnteredAndExited = Culong(0x01)
const NSTrackingCursorUpdate = Culong(0x04)
const NSTrackingActiveInKeyWindow = Culong(0x20)
const NSTrackingAssumeInside = Culong(0x100)
const NSTrackingInVisibleRect = Culong(0x200)
const NSTrackingEnabledDuringMouseDrag = Culong(0x400)

# The numbers macOS gives the keys of a keyboard ("virtual key codes"), by
# position, whatever the layout. This is GLFW's table (createKeyTables in
# cocoa_init.m), converted by a program rather than by hand.
const MAC_KEY_CODES = Pair{Int,Button}[
    0x00 => Buttons.key_a, 0x01 => Buttons.key_s, 0x02 => Buttons.key_d, 0x03 => Buttons.key_f,
    0x04 => Buttons.key_h, 0x05 => Buttons.key_g, 0x06 => Buttons.key_z, 0x07 => Buttons.key_x,
    0x08 => Buttons.key_c, 0x09 => Buttons.key_v, 0x0a => Buttons.key_world_1, 0x0b => Buttons.key_b,
    0x0c => Buttons.key_q, 0x0d => Buttons.key_w, 0x0e => Buttons.key_e, 0x0f => Buttons.key_r,
    0x10 => Buttons.key_y, 0x11 => Buttons.key_t, 0x12 => Buttons.key_1, 0x13 => Buttons.key_2,
    0x14 => Buttons.key_3, 0x15 => Buttons.key_4, 0x16 => Buttons.key_6, 0x17 => Buttons.key_5,
    0x18 => Buttons.key_equal, 0x19 => Buttons.key_9, 0x1a => Buttons.key_7, 0x1b => Buttons.key_minus,
    0x1c => Buttons.key_8, 0x1d => Buttons.key_0, 0x1e => Buttons.key_right_bracket, 0x1f => Buttons.key_o,
    0x20 => Buttons.key_u, 0x21 => Buttons.key_left_bracket, 0x22 => Buttons.key_i, 0x23 => Buttons.key_p,
    0x24 => Buttons.key_enter, 0x25 => Buttons.key_l, 0x26 => Buttons.key_j, 0x27 => Buttons.key_apostrophe,
    0x28 => Buttons.key_k, 0x29 => Buttons.key_semicolon, 0x2a => Buttons.key_backslash, 0x2b => Buttons.key_comma,
    0x2c => Buttons.key_slash, 0x2d => Buttons.key_n, 0x2e => Buttons.key_m, 0x2f => Buttons.key_period,
    0x30 => Buttons.key_tab, 0x31 => Buttons.key_space, 0x32 => Buttons.key_grave_accent, 0x33 => Buttons.key_backspace,
    0x35 => Buttons.key_escape, 0x36 => Buttons.key_right_super, 0x37 => Buttons.key_left_super, 0x38 => Buttons.key_left_shift,
    0x39 => Buttons.key_caps_lock, 0x3a => Buttons.key_left_alt, 0x3b => Buttons.key_left_control, 0x3c => Buttons.key_right_shift,
    0x3d => Buttons.key_right_alt, 0x3e => Buttons.key_right_control, 0x40 => Buttons.key_f17, 0x41 => Buttons.key_kp_decimal,
    0x43 => Buttons.key_kp_multiply, 0x45 => Buttons.key_kp_add, 0x47 => Buttons.key_num_lock, 0x4b => Buttons.key_kp_divide,
    0x4c => Buttons.key_kp_enter, 0x4e => Buttons.key_kp_subtract, 0x4f => Buttons.key_f18, 0x50 => Buttons.key_f19,
    0x51 => Buttons.key_kp_equal, 0x52 => Buttons.key_kp_0, 0x53 => Buttons.key_kp_1, 0x54 => Buttons.key_kp_2,
    0x55 => Buttons.key_kp_3, 0x56 => Buttons.key_kp_4, 0x57 => Buttons.key_kp_5, 0x58 => Buttons.key_kp_6,
    0x59 => Buttons.key_kp_7, 0x5a => Buttons.key_f20, 0x5b => Buttons.key_kp_8, 0x5c => Buttons.key_kp_9,
    0x60 => Buttons.key_f5, 0x61 => Buttons.key_f6, 0x62 => Buttons.key_f7, 0x63 => Buttons.key_f3,
    0x64 => Buttons.key_f8, 0x65 => Buttons.key_f9, 0x67 => Buttons.key_f11, 0x69 => Buttons.key_print_screen,
    0x6a => Buttons.key_f16, 0x6b => Buttons.key_f14, 0x6d => Buttons.key_f10, 0x6e => Buttons.key_menu,
    0x6f => Buttons.key_f12, 0x71 => Buttons.key_f15, 0x72 => Buttons.key_insert, 0x73 => Buttons.key_home,
    0x74 => Buttons.key_page_up, 0x75 => Buttons.key_delete, 0x76 => Buttons.key_f4, 0x77 => Buttons.key_end,
    0x78 => Buttons.key_f2, 0x79 => Buttons.key_page_down, 0x7a => Buttons.key_f1, 0x7b => Buttons.key_left,
    0x7c => Buttons.key_right, 0x7d => Buttons.key_down, 0x7e => Buttons.key_up,
]

const MAC_KEY_TO_BUTTON = let table = zeros(UInt8, 256)
    for (code, button) in MAC_KEY_CODES
        table[code + 1] = Int(button)
    end
    table
end

# The modifier flag that goes with a modifier key; zero for other keys.
# (translateKeyToModifierFlag in cocoa_window.m)
function _cocoa_modifier_flag(button::Int)
    (button == Int(Buttons.key_left_shift) || button == Int(Buttons.key_right_shift)) &&
        return NSEventModifierFlagShift
    (button == Int(Buttons.key_left_control) || button == Int(Buttons.key_right_control)) &&
        return NSEventModifierFlagControl
    (button == Int(Buttons.key_left_alt) || button == Int(Buttons.key_right_alt)) &&
        return NSEventModifierFlagOption
    (button == Int(Buttons.key_left_super) || button == Int(Buttons.key_right_super)) &&
        return NSEventModifierFlagCommand
    button == Int(Buttons.key_caps_lock) && return NSEventModifierFlagCapsLock
    return Culong(0)
end

# ---------------------------------------------------------------------------
# State.

# What is kept for each window. GLFW keeps the same things in its window
# structure and in instance variables of its view; here the Objective-C
# objects carry no data of ours, and are found in the tables of the backend.
mutable struct CocoaWindow
    const window::id                # the NSWindow, which is also the handle
    const view::id                  # its content view, a FrontPaneView
    const delegate::id              # a FrontPaneWindowDelegate
    const inbox::Inbox
    layer::id                       # the CAMetalLayer, once there is a surface, or the
                                    # CALayer that frames are copied to (`_show_pixels!`)
    tracking_area::id
    cursor::id                      # the NSCursor to show over the window
    const pressed::Vector{Bool}     # by button number: what is held down
    width::Float64                  # of the view, in points
    height::Float64
    framebuffer_width::Float64      # of the view, in pixels
    framebuffer_height::Float64
    scale::Float64
    text_input::Bool                # text is being entered
    caret::NTuple{4,Float64}        # where, in pixels from the top-left corner
    marked_length::Int              # of the text an input method is composing
    inside::Bool                    # the mouse is over the view
    # Locking the mouse (see `_set_mouse_lock!`): whether the application
    # wants it, and whether it is in effect.
    lock_wanted::Bool
    locked::Bool
    # How far the pointer was moved by `CGWarpMouseCursorPosition` since the
    # last mouse event, in points, y down. The next event's deltaX / deltaY
    # include that jump, so it is taken off. (cursorWarpDeltaX/Y in GLFW)
    warp_dx::Float64
    warp_dy::Float64
end

mutable struct CocoaBackend <: Backend
    const application::id                       # NSApp
    delegate::id                                # a FrontPaneApplicationDelegate
    const windows::Dict{id,CocoaWindow}         # by NSWindow
    const views::Dict{id,CocoaWindow}           # by content view
    const delegates::Dict{id,CocoaWindow}       # by window delegate
    const cursors::Vector{id}                   # by Int(cursor) + 1
    const view_class::id
    const window_class::id
    const window_delegate_class::id
    const run_loop_mode::id                     # NSDefaultRunLoopMode
    const pasteboard_type::id                   # NSPasteboardTypeString
    cascade::NSPoint                            # where the next window goes
    # `[NSCursor hide]` counts, and every one must be matched by an unhide;
    # this says whether we owe one. It is for the whole application, as only
    # the window that has the keyboard can have the mouse locked.
    # (_glfw.ns.cursorHidden)
    cursor_hidden::Bool
    # The file dialogs that are open, by their numbers: the NSOpenPanel or
    # NSSavePanel, which is kept until it is answered, and what it is for
    # (see "The file dialog").
    const panels::Dict{UInt64,Tuple{id,FileDialog}}
end

# The methods of our Objective-C classes are called by AppKit with nothing but
# the object, so they find the backend here. Main thread only.
const COCOA = Ref{Union{Nothing,CocoaBackend}}(nothing)

function _cocoa_window(table::Symbol, object::id)
    backend = COCOA[]
    backend === nothing && return nothing
    return table === :view ? get(backend.views, object, nothing) :
           table === :delegate ? get(backend.delegates, object, nothing) :
           get(backend.windows, object, nothing)
end

# ---------------------------------------------------------------------------
# What happened, turned into events.

# A key or mouse button went down or up. A press of what is already down is a
# repeat, and a release of what is not down is ignored. (_glfwInputKey in input.c)
function _cocoa_button!(w::CocoaWindow, button::Int, pressed::Bool)
    (1 <= button <= length(w.pressed)) || return
    was = w.pressed[button]
    !pressed && !was && return
    w.pressed[button] = pressed
    _post!(w.inbox, EventTags.button; button, pressed, repeat = pressed && was)
    return
end

function _cocoa_key!(w::CocoaWindow, event::id, pressed::Bool)
    code = @msg Cushort event "keyCode"
    code < length(MAC_KEY_TO_BUTTON) || return 0
    button = Int(MAC_KEY_TO_BUTTON[code + 1])
    button == 0 || _cocoa_button!(w, button, pressed)
    return button
end

# The size of the view in points and in pixels, and the ratio between them.
# (windowDidResize: and viewDidChangeBackingProperties in cocoa_window.m)
function _cocoa_update_size!(w::CocoaWindow)
    content = @msg NSRect w.view "frame"
    pixels = @msg NSRect w.view "convertRectToBacking:" NSRect => content
    changed = false
    scale = content.width > 0 ? pixels.width / content.width : w.scale
    if scale != w.scale
        # The layer has to be told; nothing else does.
        w.layer == nil || @msg Cvoid w.layer "setContentsScale:" Cdouble =>
            (@msg Cdouble w.window "backingScaleFactor")
        w.scale = scale
        @atomic w.inbox.scale = scale
        changed = true
    end
    if pixels.width != w.framebuffer_width || pixels.height != w.framebuffer_height
        w.framebuffer_width, w.framebuffer_height = pixels.width, pixels.height
        @atomic w.inbox.framebuffer = _pack_size(floor(Int, pixels.width), floor(Int, pixels.height))
        changed = true
    end
    if content.width != w.width || content.height != w.height
        w.width, w.height = content.width, content.height
        w.inbox.logical_width = floor(Int32, content.width)
        w.inbox.logical_height = floor(Int32, content.height)
    end
    changed && _post!(w.inbox, EventTags.resize)
    return
end

# Mouse positions arrive in points, measured from the bottom-left corner of
# the window. Events carry pixels from the top-left corner.
function _cocoa_motion!(w::CocoaWindow, event::id)
    x, y = _cocoa_pixels(w, @msg NSPoint event "locationInWindow")
    _post!(w.inbox, EventTags.motion; x, y)
    return
end

function _cocoa_pixels(w::CocoaWindow, position::NSPoint)
    content = @msg NSRect w.view "frame"
    scale_x = content.width > 0 ? w.framebuffer_width / content.width : 1.0
    scale_y = content.height > 0 ? w.framebuffer_height / content.height : 1.0
    return position.x * scale_x, (content.height - position.y) * scale_y
end

# Whether the mouse is over the part of the window we draw. (cursorInContentArea)
function _cocoa_mouse_inside(w::CocoaWindow)
    position = @msg NSPoint w.window "mouseLocationOutsideOfEventStream"
    frame = @msg NSRect w.view "frame"
    return (@msg BOOL w.view "mouse:inRect:" NSPoint => position NSRect => frame) != NO
end

# (updateCursorImage, for a cursor that is always shown)
function _cocoa_show_cursor(w::CocoaWindow)
    cursor = w.cursor != nil ? w.cursor : (@msg id _objc_class("NSCursor") "arrowCursor")
    @msg Cvoid cursor "set"
    return
end

# ---------------------------------------------------------------------------
# Locking the mouse (see "Locking the mouse" in platform.jl). (updateCursorMode,
# hideCursor, showCursor and _glfwSetCursorPosCocoa in cocoa_window.m, for
# GLFW_CURSOR_DISABLED)
#
# macOS can leave the pointer where it is while the mouse moves, with
# `CGAssociateMouseAndMouseCursorPosition(false)`, and still reports every
# move, as the deltaX and deltaY of the events. So locking is: put the pointer
# where the application thinks it is, detach it from the mouse, and hide it.
# The pointer then stays over the view, so that clicks land there and not in
# whatever is under a pointer that has wandered off.

# `connected` is a `boolean_t`, an int.
_cocoa_associate_mouse(connected::Bool) =
    ccall((:CGAssociateMouseAndMouseCursorPosition, CORE_GRAPHICS), Int32, (Cint,), connected)

function _cocoa_hide_cursor!(backend::CocoaBackend, hide::Bool)
    backend.cursor_hidden == hide && return
    if hide
        @msg Cvoid _objc_class("NSCursor") "hide"
    else
        @msg Cvoid _objc_class("NSCursor") "unhide"
    end
    backend.cursor_hidden = hide
    return
end

# Put the pointer at `at`, in pixels from the top-left corner of the view.
# Core Graphics measures the desktop in points from the top-left corner of
# the main display, the one with the menu bar; Cocoa from its bottom-left
# corner. GLFW subtracts one pixel on the way to the window's coordinates
# and one on the way back; they cancel, and are left out here.
# (_glfwSetCursorPosCocoa and _glfwTransformYCocoa)
function _cocoa_warp!(w::CocoaWindow, at::Tuple{Float64,Float64})
    content = @msg NSRect w.view "frame"
    # The inverse of `_cocoa_motion!`.
    scale_x = content.width > 0 ? w.framebuffer_width / content.width : 1.0
    scale_y = content.height > 0 ? w.framebuffer_height / content.height : 1.0
    # In points, in the window's coordinates: from its bottom-left corner, y up.
    target = NSPoint(content.x + at[1] / scale_x, content.y + content.height - at[2] / scale_y)
    now = @msg NSPoint w.window "mouseLocationOutsideOfEventStream"
    w.warp_dx += target.x - now.x
    w.warp_dy += now.y - target.y       # deltaY points down
    on_screen = @msg NSRect w.window "convertRectToScreen:" NSRect => NSRect(target.x, target.y, 0, 0)
    main = ccall((:CGDisplayBounds, CORE_GRAPHICS), NSRect, (UInt32,),
                 ccall((:CGMainDisplayID, CORE_GRAPHICS), UInt32, ()))
    ccall((:CGWarpMouseCursorPosition, CORE_GRAPHICS), Int32, (NSPoint,),
          NSPoint(on_screen.x, main.height - on_screen.y))
    return
end

# Lock the mouse to `w`, which has the keyboard.
function _cocoa_lock!(backend::CocoaBackend, w::CocoaWindow)
    w.locked && return
    _, at = _lock_request(w.inbox)
    # Over the view: in the middle if the application does not know where
    # the mouse is, and inside it if the view has become smaller since.
    width, height = w.framebuffer_width, w.framebuffer_height
    x, y = isnan(at[1]) || isnan(at[2]) ? (width / 2, height / 2) :
           (clamp(at[1], 0.0, max(width - 1, 0.0)),
            clamp(at[2], 0.0, max(height - 1, 0.0)))
    # Warped while still attached, as GLFW does.
    _cocoa_warp!(w, (x, y))
    _cocoa_associate_mouse(false)
    w.locked = true
    _cocoa_hide_cursor!(backend, true)
    _set_locked!(w.inbox, true)
    return
end

# Let go of the mouse, putting the pointer back at `at` unless that is `nothing`.
function _cocoa_unlock!(backend::CocoaBackend, w::CocoaWindow,
                        at::Union{Nothing,Tuple{Float64,Float64}})
    w.locked || return
    w.locked = false
    if at !== nothing && !isnan(at[1]) && !isnan(at[2])
        # Whatever happens here, the rest has to: it undoes what locking did.
        try
            _cocoa_warp!(w, at)
        catch
        end
    end
    # Attached again right after the warp, which otherwise leaves the
    # pointer stuck for a moment (the "HACK" in _glfwSetCursorPosCocoa).
    _cocoa_associate_mouse(true)
    _cocoa_hide_cursor!(backend, false)
    _set_locked!(w.inbox, false)
    # The pointer did not move as far as the tracking area knows; it may have
    # been elsewhere. Show the application's cursor if it is over the view.
    w.inside = _cocoa_mouse_inside(w)
    w.inside && _cocoa_show_cursor(w)
    return
end

# While the mouse is locked: how far it moved. deltaX and deltaY are in points,
# with y down like ours, and include the system's acceleration: NSEvent has
# nothing without it. (mouseMoved: in cocoa_window.m, for GLFW_CURSOR_DISABLED)
function _cocoa_motion_amount!(w::CocoaWindow, event::id, warp_dx::Float64, warp_dy::Float64)
    dx = (@msg Cdouble event "deltaX") - warp_dx
    dy = (@msg Cdouble event "deltaY") - warp_dy
    scale_x = w.width > 0 ? w.framebuffer_width / w.width : 1.0
    scale_y = w.height > 0 ? w.framebuffer_height / w.height : 1.0
    (dx != 0 || dy != 0) && _post!(w.inbox, EventTags.motion; x = dx * scale_x,
                                   y = dy * scale_y, relative = true)
    return
end

# ---------------------------------------------------------------------------
# The content view: FrontPaneView, an NSView that takes keyboard, mouse and
# text input. Each function below is one of its methods; `self` is the view
# and `selector` the name it was called by. (GLFWContentView)
#
# Every one of them is called from Objective-C, so none may throw.

_view_yes(self::id, selector::id)::BOOL = YES
_view_accepts_first_mouse(self::id, selector::id, event::id)::BOOL = YES

# The window's contents have to be drawn again. (updateLayer and drawRect:)
function _view_damaged(self::id, selector::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _post!(w.inbox, EventTags.resize)
    catch
    end
    return
end

function _view_draw_rect(self::id, selector::id, rect::NSRect)::Cvoid
    _view_damaged(self, selector)
    return
end

function _view_cursor_update(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _cocoa_show_cursor(w)
    catch
    end
    return
end

function _view_mouse_button(self::id, pressed::Bool, number::Int)
    try
        w = _cocoa_window(:view, self)
        (w === nothing || !(0 <= number < _MOUSE_BUTTON_COUNT)) && return
        _cocoa_button!(w, _FIRST_MOUSE_BUTTON + number, pressed)
    catch
    end
    return
end

_view_mouse_down(self::id, selector::id, event::id)::Cvoid = _view_mouse_button(self, true, 0)
_view_mouse_up(self::id, selector::id, event::id)::Cvoid = _view_mouse_button(self, false, 0)
_view_right_mouse_down(self::id, selector::id, event::id)::Cvoid = _view_mouse_button(self, true, 1)
_view_right_mouse_up(self::id, selector::id, event::id)::Cvoid = _view_mouse_button(self, false, 1)
_view_other_mouse_down(self::id, selector::id, event::id)::Cvoid =
    _view_mouse_button(self, true, Int(@msg Clong event "buttonNumber"))
_view_other_mouse_up(self::id, selector::id, event::id)::Cvoid =
    _view_mouse_button(self, false, Int(@msg Clong event "buttonNumber"))

# Also what the three "dragged" methods do: a drag is a move with a button down.
#
# A window that has the keyboard is told of every move of the mouse, also over
# its title bar and outside it. Those are left out, so that the mouse stays
# "nowhere" after it has left; while a button is held they are a drag, which
# is followed wherever it goes. GLFW passes them all on, since it reports
# leaving separately from positions.
#
# While the mouse is locked, the pointer stays put and only amounts are
# reported; positions would be dropped by `_post!` anyway.
function _view_mouse_moved(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing && return
        # A warp shows in the first event after it, and only that one.
        warp_dx, warp_dy = w.warp_dx, w.warp_dy
        w.warp_dx = w.warp_dy = 0.0
        if w.locked
            _cocoa_motion_amount!(w, event, warp_dx, warp_dy)
        else
            # The tracking area assumes the mouse starts inside, so a window
            # that opens away from the mouse is not told when it comes in: a
            # move over the view is taken as entering. (`NSTrackingAssumeInside`)
            if !w.inside && _cocoa_mouse_inside(w)
                w.inside = true
                _cocoa_show_cursor(w)
            end
            held = any(@view w.pressed[_FIRST_MOUSE_BUTTON:end])
            (w.inside || held) && _cocoa_motion!(w, event)
        end
    catch
    end
    return
end

# The mouse is no longer over the view: reported as a move to nowhere.
function _cocoa_mouse_left!(w::CocoaWindow)
    w.inside || return
    w.inside = false
    _post!(w.inbox, EventTags.motion)
    return
end

function _view_mouse_exited(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _cocoa_mouse_left!(w)
    catch
    end
    return
end

function _view_mouse_entered(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || (w.inside = true)
    catch
    end
    return
end

function _view_backing_changed(self::id, selector::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _cocoa_update_size!(w)
    catch
    end
    return
end

# AppKit asks for this whenever the view's shape changes. The area covers the
# whole view and follows it, and is what makes the view hear about the mouse
# entering and leaving and about when to set its cursor. (updateTrackingAreas)
function _view_update_tracking_areas(self::id, selector::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        if w !== nothing
            if w.tracking_area != nil
                @msg Cvoid self "removeTrackingArea:" id => w.tracking_area
                _objc_release(w.tracking_area)
                w.tracking_area = nil
            end
            options = NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow |
                      NSTrackingEnabledDuringMouseDrag | NSTrackingCursorUpdate |
                      NSTrackingInVisibleRect | NSTrackingAssumeInside
            bounds = @msg NSRect self "bounds"
            w.tracking_area = @msg id (@msg id _objc_class("NSTrackingArea") "alloc") #=
                =# "initWithRect:options:owner:userInfo:" NSRect => bounds Culong => options #=
                =# id => self id => nil
            @msg Cvoid self "addTrackingArea:" id => w.tracking_area
        end
        # [super updateTrackingAreas]
        super = Ref((self, _objc_class("NSView")))
        ccall((:objc_msgSendSuper, libobjc), Cvoid, (Ptr{Tuple{id,id}}, id),
              super, _objc_selector("updateTrackingAreas"))
    catch
    end
    return
end

function _view_key_down(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing && return
        _cocoa_key!(w, event, true)
        # Let the system work out what text the key makes, if any, through the
        # keyboard layout and the input method. It answers by calling
        # `insertText:replacementRange:` and the methods around it, below.
        events = @msg id _objc_class("NSArray") "arrayWithObject:" id => event
        @msg Cvoid self "interpretKeyEvents:" id => events
    catch
    end
    return
end

function _view_key_up(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _cocoa_key!(w, event, false)
    catch
    end
    return
end

# A modifier key went down or up. The event only says which key and what the
# modifiers are now, so whether it was a press follows from what we know of
# the key. (flagsChanged: in cocoa_window.m)
function _view_flags_changed(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing && return
        flags = (@msg Culong event "modifierFlags") & NSEventModifierFlagDeviceIndependentFlagsMask
        code = @msg Cushort event "keyCode"
        code < length(MAC_KEY_TO_BUTTON) || return
        button = Int(MAC_KEY_TO_BUTTON[code + 1])
        button == 0 && return
        # With the flag up, the key is down unless we already have it down:
        # the other key of the pair may be the one holding the flag up.
        pressed = _cocoa_modifier_flag(button) & flags != 0 && !w.pressed[button]
        _cocoa_button!(w, button, pressed)
    catch
    end
    return
end

function _view_scroll_wheel(self::id, selector::id, event::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing && return
        x = @msg Cdouble event "scrollingDeltaX"
        y = @msg Cdouble event "scrollingDeltaY"
        # Trackpads and the like report points; a tenth of that is about a notch.
        if (@msg BOOL event "hasPreciseScrollingDeltas") != NO
            x *= 0.1
            y *= 0.1
        end
        (x != 0 || y != 0) && _post!(w.inbox, EventTags.scroll; x, y)
    catch
    end
    return
end

# --- Text, through the NSTextInputClient protocol. An input method (for
# Chinese, Japanese, accents typed with dead keys, ...) holds a text that is
# still being composed, the "marked" text, and asks the view about it.

function _view_has_marked_text(self::id, selector::id)::BOOL
    w = _cocoa_window(:view, self)
    return w !== nothing && w.marked_length > 0 ? YES : NO
end

function _view_marked_range(self::id, selector::id)::NSRange
    w = _cocoa_window(:view, self)
    (w === nothing || w.marked_length <= 0) && return EMPTY_RANGE
    return NSRange(0, w.marked_length)
end

_view_selected_range(self::id, selector::id)::NSRange = EMPTY_RANGE

function _view_set_marked_text(self::id, selector::id, string::id, selected::NSRange,
                               replacement::NSRange)::Cvoid
    try
        w = _cocoa_window(:view, self)
        # An NSString or an NSAttributedString; both know their length.
        w === nothing || (w.marked_length = string == nil ? 0 : Int(@msg Culong string "length"))
    catch
    end
    return
end

function _view_unmark_text(self::id, selector::id)::Cvoid
    w = _cocoa_window(:view, self)
    w === nothing || (w.marked_length = 0)
    return
end

function _view_valid_attributes(self::id, selector::id)::id
    try
        return @msg id _objc_class("NSArray") "array"
    catch
        return nil
    end
end

_view_attributed_substring(self::id, selector::id, range::NSRange, actual::Ptr{NSRange})::id = nil
_view_character_index(self::id, selector::id, point::NSPoint)::Culong = Culong(0)

# Where on the screen the text is, so that the input method can put its window
# next to it. GLFW answers with a corner of the window; this answers with the
# caret that `start_text_input!` was told, when there is one.
function _view_first_rect(self::id, selector::id, range::NSRange, actual::Ptr{NSRange})::NSRect
    try
        w = _cocoa_window(:view, self)
        w === nothing && return NSRect(0, 0, 0, 0)
        scale = w.scale > 0 ? w.scale : 1.0
        x, y, width, height = w.text_input ? w.caret : (0.0, 0.0, 0.0, 0.0)
        # From pixels below the top-left corner to points above the bottom-left one.
        in_view = NSRect(x / scale, w.height - (y + height) / scale, width / scale, height / scale)
        in_window = @msg NSRect self "convertRect:toView:" NSRect => in_view id => nil
        return @msg NSRect w.window "convertRectToScreen:" NSRect => in_window
    catch
        return NSRect(0, 0, 0, 0)
    end
end

# Text was entered. (insertText:replacementRange: in cocoa_window.m, and the
# filter of _glfwInputChar in input.c)
function _view_insert_text(self::id, selector::id, string::id, replacement::NSRange)::Cvoid
    try
        w = _cocoa_window(:view, self)
        (w === nothing || string == nil) && return
        # What was being composed has become this text. GLFW leaves the
        # marked text as it was, which makes an input method think there is
        # still something to finish.
        w.marked_length = 0
        backend = COCOA[]
        if backend !== nothing
            # A key pressed together with Command is a shortcut, not text.
            event = @msg id backend.application "currentEvent"
            event != nil && (@msg Culong event "modifierFlags") & NSEventModifierFlagCommand != 0 && return
        end
        attributed = (@msg BOOL string "isKindOfClass:" id => _objc_class("NSAttributedString")) != NO
        text = _string(attributed ? (@msg id string "string") : string)
        # Left out: control characters, and the private codes macOS uses for
        # keys such as the arrows and the function keys.
        text = filter(c -> !(c < ' ' || '\x7f' <= c < '\ua0' || '' <= c <= ''), text)
        isempty(text) || _post!(w.inbox, EventTags.text; text)
    catch
    end
    return
end

# The key was a command rather than text (an arrow, Enter, ...); it has
# already been reported as a key press.
_view_do_command(self::id, selector::id, command::id)::Cvoid = nothing

# Dragging and dropping (NSDraggingDestination; see "Dragging and dropping"
# in platform.jl for what is done with it). What is dragged is on a
# pasteboard of its own: files as file URLs, text as a string. A link, a URL
# that is not a file, is taken as files are (see "Dragging and dropping" in
# platform.jl): a target that takes text gets its URL. Whatever the
# view says it would take, it takes as a copy, so that the program it comes
# from never takes the drop as a move and deletes the files; GLFW says
# "generic", which here is only the fallback. (GLFW's cocoa_window.m, which
# takes files only)

# The constants of AppKit that dragging uses, looked up once: it asks many
# times a second. Only the main thread drags.
const COCOA_DRAG_CONSTANTS = Dict{Symbol,id}()
_cocoa_drag_constant(name::Symbol) = get!(() -> _objc_constant(APPKIT, name), COCOA_DRAG_CONSTANTS, name)

# Whether the drag offers files (or a link), and text.
function _cocoa_drag_offer(sender::id)
    pasteboard = @msg id sender "draggingPasteboard"
    types = @msg id pasteboard "types"
    offers(name::Symbol) = (type = _cocoa_drag_constant(name);
        type != nil && types != nil && (@msg BOOL types "containsObject:" id => type) != NO)
    return offers(:NSPasteboardTypeFileURL) || offers(:NSPasteboardTypeURL), offers(:NSPasteboardTypeString)
end

# Entered, and moved: whether it would be taken here, and how.
function _view_dragging_updated(self::id, selector::id, sender::id)::Culong
    try
        w = _cocoa_window(:view, self)
        w === nothing && return NSDragOperationNone
        files, text = _cocoa_drag_offer(sender)
        x, y = _cocoa_pixels(w, @msg NSPoint sender "draggingLocation")
        _drag_over!(w.inbox, x, y, files, text) || return NSDragOperationNone
        allowed = @msg Culong sender "draggingSourceOperationMask"
        return allowed & NSDragOperationCopy != 0 ? NSDragOperationCopy :
               allowed & NSDragOperationGeneric != 0 ? NSDragOperationGeneric : NSDragOperationNone
    catch
    end
    return NSDragOperationNone
end

function _view_dragging_exited(self::id, selector::id, sender::id)::Cvoid
    try
        w = _cocoa_window(:view, self)
        w === nothing || _drag_end!(w.inbox)
    catch
    end
    return
end

# Dropped. (performDragOperation:)
function _view_perform_drag(self::id, selector::id, sender::id)::BOOL
    try
        w = _cocoa_window(:view, self)
        w === nothing && return NO
        @autoreleasepool begin
            pasteboard = @msg id sender "draggingPasteboard"
            files, text = _cocoa_drag_offer(sender)
            x, y = _cocoa_pixels(w, @msg NSPoint sender "draggingLocation")
            dropped = _drop!(w.inbox, x, y, files, text,
                             () -> _cocoa_dropped_files(pasteboard), () -> _cocoa_dropped_text(pasteboard))
            return dropped ? YES : NO
        end
    catch
    end
    return NO
end

# The URLs on `pasteboard`: the paths of the files, and as text, a path for
# each file and the URL of anything else.
function _cocoa_dropped_files(pasteboard::id)
    classes = @msg id _objc_class("NSArray") "arrayWithObject:" id => _objc_class("NSURL")
    urls = @msg id pasteboard "readObjectsForClasses:options:" id => classes id => nil
    paths, lines = String[], String[]
    for index in 0:(urls == nil ? -1 : Int(@msg Culong urls "count") - 1)
        url = @msg id urls "objectAtIndex:" Culong => index
        if (@msg BOOL url "isFileURL") != NO
            path = @msg Ptr{UInt8} url "fileSystemRepresentation"
            path == C_NULL && continue
            push!(paths, unsafe_string(path))
            push!(lines, last(paths))
        else
            string = @msg id url "absoluteString"
            characters = string == nil ? Ptr{UInt8}(C_NULL) : @msg Ptr{UInt8} string "UTF8String"
            characters == C_NULL || push!(lines, unsafe_string(characters))
        end
    end
    return _dropped_files(paths, lines)
end

function _cocoa_dropped_text(pasteboard::id)
    type = _cocoa_drag_constant(:NSPasteboardTypeString)
    type == nil && return nothing
    string = @msg id pasteboard "stringForType:" id => type
    string == nil && return nothing
    characters = @msg Ptr{UInt8} string "UTF8String"
    characters == C_NULL && return nothing
    text = unsafe_string(characters)
    return isvalid(text) ? text : nothing
end

function _cocoa_view_class()
    class, new = _objc_new_class("FrontPaneView", "NSView")
    new || return class
    yes = @cfunction(_view_yes, BOOL, (id, id))
    for selector in ("isOpaque", "canBecomeKeyView", "acceptsFirstResponder", "wantsUpdateLayer")
        _objc_add_method(class, selector, yes, BOOL_CODE * "@:")
    end
    _objc_add_method(class, "acceptsFirstMouse:",
        @cfunction(_view_accepts_first_mouse, BOOL, (id, id, id)), BOOL_CODE * "@:@")
    _objc_add_method(class, "updateLayer", @cfunction(_view_damaged, Cvoid, (id, id)), "v@:")
    _objc_add_method(class, "drawRect:",
        @cfunction(_view_draw_rect, Cvoid, (id, id, NSRect)), "v@:" * RECT_CODE)
    _objc_add_method(class, "viewDidChangeBackingProperties",
        @cfunction(_view_backing_changed, Cvoid, (id, id)), "v@:")
    _objc_add_method(class, "updateTrackingAreas",
        @cfunction(_view_update_tracking_areas, Cvoid, (id, id)), "v@:")

    # The methods that take one event and return nothing.
    moved = @cfunction(_view_mouse_moved, Cvoid, (id, id, id))
    for (selector, implementation) in (
            "cursorUpdate:" => @cfunction(_view_cursor_update, Cvoid, (id, id, id)),
            "mouseDown:" => @cfunction(_view_mouse_down, Cvoid, (id, id, id)),
            "mouseUp:" => @cfunction(_view_mouse_up, Cvoid, (id, id, id)),
            "rightMouseDown:" => @cfunction(_view_right_mouse_down, Cvoid, (id, id, id)),
            "rightMouseUp:" => @cfunction(_view_right_mouse_up, Cvoid, (id, id, id)),
            "otherMouseDown:" => @cfunction(_view_other_mouse_down, Cvoid, (id, id, id)),
            "otherMouseUp:" => @cfunction(_view_other_mouse_up, Cvoid, (id, id, id)),
            "mouseMoved:" => moved, "mouseDragged:" => moved,
            "rightMouseDragged:" => moved, "otherMouseDragged:" => moved,
            "mouseExited:" => @cfunction(_view_mouse_exited, Cvoid, (id, id, id)),
            "mouseEntered:" => @cfunction(_view_mouse_entered, Cvoid, (id, id, id)),
            "keyDown:" => @cfunction(_view_key_down, Cvoid, (id, id, id)),
            "keyUp:" => @cfunction(_view_key_up, Cvoid, (id, id, id)),
            "flagsChanged:" => @cfunction(_view_flags_changed, Cvoid, (id, id, id)),
            "scrollWheel:" => @cfunction(_view_scroll_wheel, Cvoid, (id, id, id)))
        _objc_add_method(class, selector, implementation, "v@:@")
    end

    # NSTextInputClient.
    _objc_add_method(class, "hasMarkedText",
        @cfunction(_view_has_marked_text, BOOL, (id, id)), BOOL_CODE * "@:")
    _objc_add_method(class, "markedRange",
        @cfunction(_view_marked_range, NSRange, (id, id)), RANGE_CODE * "@:")
    _objc_add_method(class, "selectedRange",
        @cfunction(_view_selected_range, NSRange, (id, id)), RANGE_CODE * "@:")
    _objc_add_method(class, "setMarkedText:selectedRange:replacementRange:",
        @cfunction(_view_set_marked_text, Cvoid, (id, id, id, NSRange, NSRange)),
        "v@:@" * RANGE_CODE * RANGE_CODE)
    _objc_add_method(class, "unmarkText", @cfunction(_view_unmark_text, Cvoid, (id, id)), "v@:")
    _objc_add_method(class, "validAttributesForMarkedText",
        @cfunction(_view_valid_attributes, id, (id, id)), "@@:")
    _objc_add_method(class, "attributedSubstringForProposedRange:actualRange:",
        @cfunction(_view_attributed_substring, id, (id, id, NSRange, Ptr{NSRange})),
        "@@:" * RANGE_CODE * "^" * RANGE_CODE)
    _objc_add_method(class, "characterIndexForPoint:",
        @cfunction(_view_character_index, Culong, (id, id, NSPoint)), "Q@:" * POINT_CODE)
    _objc_add_method(class, "firstRectForCharacterRange:actualRange:",
        @cfunction(_view_first_rect, NSRect, (id, id, NSRange, Ptr{NSRange})),
        RECT_CODE * "@:" * RANGE_CODE * "^" * RANGE_CODE)
    _objc_add_method(class, "insertText:replacementRange:",
        @cfunction(_view_insert_text, Cvoid, (id, id, id, NSRange)), "v@:@" * RANGE_CODE)
    _objc_add_method(class, "doCommandBySelector:",
        @cfunction(_view_do_command, Cvoid, (id, id, id)), "v@::")
    # NSDraggingDestination.
    _objc_add_method(class, "draggingEntered:",
        @cfunction(_view_dragging_updated, Culong, (id, id, id)), "Q@:@")
    _objc_add_method(class, "draggingUpdated:",
        @cfunction(_view_dragging_updated, Culong, (id, id, id)), "Q@:@")
    _objc_add_method(class, "draggingExited:",
        @cfunction(_view_dragging_exited, Cvoid, (id, id, id)), "v@:@")
    _objc_add_method(class, "performDragOperation:",
        @cfunction(_view_perform_drag, BOOL, (id, id, id)), BOOL_CODE * "@:@")
    # AppKit only sets up text input for a view that says it follows the protocol.
    protocol = ccall((:objc_getProtocol, libobjc), id, (Cstring,), "NSTextInputClient")
    protocol == nil && error("the window system does not know the text input protocol")
    ccall((:class_addProtocol, libobjc), BOOL, (id, id), class, protocol)
    _objc_register(class)
    return class
end

# ---------------------------------------------------------------------------
# The window class: an NSWindow that can always take the keyboard. (GLFWWindow)

function _cocoa_window_class()
    class, new = _objc_new_class("FrontPaneWindow", "NSWindow")
    new || return class
    yes = @cfunction(_view_yes, BOOL, (id, id))
    _objc_add_method(class, "canBecomeKeyWindow", yes, BOOL_CODE * "@:")
    _objc_add_method(class, "canBecomeMainWindow", yes, BOOL_CODE * "@:")
    _objc_register(class)
    return class
end

# ---------------------------------------------------------------------------
# The window delegate: told what happens to the window. (GLFWWindowDelegate)

# The user asked for the window to be closed. Whether it closes is up to the
# application, so the answer is no.
function _delegate_should_close(self::id, selector::id, sender::id)::BOOL
    try
        w = _cocoa_window(:delegate, self)
        w === nothing || _post!(w.inbox, EventTags.close)
    catch
    end
    return NO
end

function _delegate_did_resize(self::id, selector::id, notification::id)::Cvoid
    try
        w = _cocoa_window(:delegate, self)
        w === nothing || _cocoa_update_size!(w)
    catch
    end
    return
end

function _delegate_did_become_key(self::id, selector::id, notification::id)::Cvoid
    try
        w = _cocoa_window(:delegate, self)
        w === nothing && return
        # Entering and leaving are only reported to the window that has the
        # keyboard, so find out where the mouse is now.
        w.inside = _cocoa_mouse_inside(w)
        w.inside && _cocoa_show_cursor(w)
        _post!(w.inbox, EventTags.focus; state = true)
        # The lock, if it is still wanted, comes back with the keyboard, at
        # the end of this round of events (`_cocoa_relock!`).
    catch
    end
    return
end

# The window lost the keyboard, so it will not hear of the keys and buttons
# that are down being let go. Report them as let go. (_glfwInputWindowFocus)
function _delegate_did_resign_key(self::id, selector::id, notification::id)::Cvoid
    try
        w = _cocoa_window(:delegate, self)
        w === nothing && return
        for button in eachindex(w.pressed)
            w.pressed[button] && _cocoa_button!(w, button, false)
        end
        # The mouse is the other windows' while this one does not have the
        # keyboard; it is locked again when the window gets the keyboard back.
        # GLFW does nothing here and leaves the pointer detached and hidden
        # to the system; letting go ourselves does not depend on what macOS
        # does for an application that is no longer in front, and also
        # covers another window of this one getting the keyboard.
        if w.locked
            backend = COCOA[]
            backend === nothing || _cocoa_unlock!(backend, w, last(_lock_request(w.inbox)))
        end
        # Nor will it hear of the mouse leaving.
        _cocoa_mouse_left!(w)
        _post!(w.inbox, EventTags.focus; state = false)
    catch
    end
    return
end

# Whether any of the window can be seen changed: it was minimized, covered
# completely, moved to another desktop, or the reverse. GLFW notes the same
# state here, for its own use. (windowDidChangeOcclusionState:)
function _delegate_did_change_occlusion(self::id, selector::id, notification::id)::Cvoid
    try
        w = _cocoa_window(:delegate, self)
        w === nothing && return
        state = @msg Culong w.window "occlusionState"
        _post!(w.inbox, EventTags.visibility; state = state & NSWindowOcclusionStateVisible != 0)
    catch
    end
    return
end

function _cocoa_window_delegate_class()
    class, new = _objc_new_class("FrontPaneWindowDelegate", "NSObject")
    new || return class
    _objc_add_method(class, "windowShouldClose:",
        @cfunction(_delegate_should_close, BOOL, (id, id, id)), BOOL_CODE * "@:@")
    _objc_add_method(class, "windowDidResize:",
        @cfunction(_delegate_did_resize, Cvoid, (id, id, id)), "v@:@")
    _objc_add_method(class, "windowDidBecomeKey:",
        @cfunction(_delegate_did_become_key, Cvoid, (id, id, id)), "v@:@")
    _objc_add_method(class, "windowDidResignKey:",
        @cfunction(_delegate_did_resign_key, Cvoid, (id, id, id)), "v@:@")
    _objc_add_method(class, "windowDidChangeOcclusionState:",
        @cfunction(_delegate_did_change_occlusion, Cvoid, (id, id, id)), "v@:@")
    _objc_register(class)
    return class
end

# ---------------------------------------------------------------------------
# The application delegate. (GLFWApplicationDelegate)

# Quit was chosen from the menu or the Dock. The application decides when to
# stop, so every window is asked to close and the system is told no.
function _application_should_terminate(self::id, selector::id, sender::id)::Culong
    try
        backend = COCOA[]
        if backend !== nothing
            for w in values(backend.windows)
                _post!(w.inbox, EventTags.close)
            end
        end
    catch
    end
    return NSTerminateCancel
end

function _application_will_finish_launching(self::id, selector::id, notification::id)::Cvoid
    try
        backend = COCOA[]
        backend === nothing || _cocoa_create_menu_bar(backend.application)
    catch
    end
    return
end

# `[NSApp run]` in `_start_backend` is only there to let the application
# finish launching; stop it again as soon as it has.
function _application_did_finish_launching(self::id, selector::id, notification::id)::Cvoid
    try
        backend = COCOA[]
        backend === nothing && return
        # First, and on its own: if this were skipped, start-up would hang.
        @msg Cvoid backend.application "stop:" id => nil
        # `stop:` only takes effect when the loop handles another event.
        _cocoa_post_empty_event(backend.application)
    catch
    end
    return
end

function _cocoa_application_delegate_class()
    class, new = _objc_new_class("FrontPaneApplicationDelegate", "NSObject")
    new || return class
    _objc_add_method(class, "applicationShouldTerminate:",
        @cfunction(_application_should_terminate, Culong, (id, id, id)), "Q@:@")
    _objc_add_method(class, "applicationWillFinishLaunching:",
        @cfunction(_application_will_finish_launching, Cvoid, (id, id, id)), "v@:@")
    _objc_add_method(class, "applicationDidFinishLaunching:",
        @cfunction(_application_did_finish_launching, Cvoid, (id, id, id)), "v@:@")
    _objc_register(class)
    return class
end

# The name to use in the menu bar: what the application bundle says, or the
# name of the program.
function _cocoa_application_name()
    bundle = @msg id _objc_class("NSBundle") "mainBundle"
    if bundle != nil
        for key in ("CFBundleDisplayName", "CFBundleName", "CFBundleExecutable")
            name = @msg id bundle "objectForInfoDictionaryKey:" id => _nsstring(key)
            name == nil && continue
            (@msg BOOL name "isKindOfClass:" id => _objc_class("NSString")) != NO || continue
            (@msg Culong name "length") > 0 && return name
        end
    end
    return @msg id (@msg id _objc_class("NSProcessInfo") "processInfo") "processName"
end

# A program started from a terminal has no menu bar of its own; this gives it
# the usual one, with Quit, Hide, Minimize and so on. (createMenuBar)
function _cocoa_create_menu_bar(application::id)
    item(menu::id, title::id, action::String, key::String) =
        @msg id menu "addItemWithTitle:action:keyEquivalent:" id => title #=
            =# id => (isempty(action) ? nil : _objc_selector(action)) id => _nsstring(key)
    separator(menu::id) =
        @msg Cvoid menu "addItem:" id => (@msg id _objc_class("NSMenuItem") "separatorItem")
    titled(prefix::String, name::id) =
        @msg id _nsstring(prefix) "stringByAppendingString:" id => name
    new_menu() = _objc_new(_objc_class("NSMenu"))
    name = _cocoa_application_name()

    bar = new_menu()
    @msg Cvoid application "setMainMenu:" id => bar
    application_item = item(bar, _nsstring(""), "", "")
    application_menu = new_menu()
    @msg Cvoid application_item "setSubmenu:" id => application_menu
    item(application_menu, titled("About ", name), "orderFrontStandardAboutPanel:", "")
    separator(application_menu)
    services = new_menu()
    @msg Cvoid application "setServicesMenu:" id => services
    @msg Cvoid item(application_menu, _nsstring("Services"), "", "") "setSubmenu:" id => services
    _objc_release(services)
    separator(application_menu)
    item(application_menu, titled("Hide ", name), "hide:", "h")
    @msg Cvoid item(application_menu, _nsstring("Hide Others"), "hideOtherApplications:", "h") #=
        =# "setKeyEquivalentModifierMask:" Culong => (NSEventModifierFlagOption | NSEventModifierFlagCommand)
    item(application_menu, _nsstring("Show All"), "unhideAllApplications:", "")
    separator(application_menu)
    item(application_menu, titled("Quit ", name), "terminate:", "q")

    window_item = item(bar, _nsstring(""), "", "")
    _objc_release(bar)
    window_menu = @msg id (@msg id _objc_class("NSMenu") "alloc") "initWithTitle:" id => _nsstring("Window")
    @msg Cvoid application "setWindowsMenu:" id => window_menu
    @msg Cvoid window_item "setSubmenu:" id => window_menu
    item(window_menu, _nsstring("Minimize"), "performMiniaturize:", "m")
    item(window_menu, _nsstring("Zoom"), "performZoom:", "")
    separator(window_menu)
    item(window_menu, _nsstring("Bring All to Front"), "arrangeInFront:", "")
    separator(window_menu)
    @msg Cvoid item(window_menu, _nsstring("Enter Full Screen"), "toggleFullScreen:", "f") #=
        =# "setKeyEquivalentModifierMask:" Culong => (NSEventModifierFlagControl | NSEventModifierFlagCommand)

    # What makes the first menu the application menu; there is no public call for it.
    @msg id application "performSelector:withObject:" id => _objc_selector("setAppleMenu:") #=
        =# id => application_menu
    return
end

# ---------------------------------------------------------------------------
# The backend interface.

# An event that does nothing, to make a waiting `_process_events!` return.
# (_glfwPostEmptyEventCocoa)
function _cocoa_post_empty_event(application::id)
    event = @msg id _objc_class("NSEvent") #=
        =# "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:" #=
        =# Culong => NSEventTypeApplicationDefined NSPoint => NSPoint(0, 0) Culong => 0 #=
        =# Cdouble => 0.0 Clong => 0 id => nil Cshort => 0 Clong => 0 Clong => 0
    @msg Cvoid application "postEvent:atStart:" id => event BOOL => YES
    return
end

# (_glfwInitCocoa)
function _start_backend(::Type{CocoaBackend}, platform::Platform)
    ccall(:pthread_main_np, Cint, ()) == 0 && error(
        "FrontPane needs Julia's first thread to be the thread the process started on, " *
        "which macOS reserves for windows; this process was set up differently.")
    Libdl.dlopen(APPKIT)
    # Without a login session on the screen (over ssh, on some build machines)
    # AppKit stops the program rather than report an error. Ask first.
    session = ccall((:CGSessionCopyCurrentDictionary, CORE_GRAPHICS), Ptr{Cvoid}, ())
    session == C_NULL && error("there is no screen session to open windows in; " *
                               "use `open_window(headless = true)`")
    ccall((:CFRelease, CORE_FOUNDATION), Cvoid, (Ptr{Cvoid},), session)
    @autoreleasepool begin
        # Cocoa only takes its own precautions for threads once it has seen a
        # thread of its own being started. Julia's threads are not that, and
        # rendering happens on them, so start one that does nothing. GLFW
        # does the same with a method of a helper class.
        @msg Cvoid _objc_class("NSThread") "detachNewThreadSelector:toTarget:withObject:" #=
            =# id => _objc_selector("class") id => _objc_class("NSObject") id => nil

        application = @msg id _objc_class("NSApplication") "sharedApplication"
        application == nil && error("could not connect to the window system")
        backend = CocoaBackend(application, nil, Dict{id,CocoaWindow}(), Dict{id,CocoaWindow}(),
            Dict{id,CocoaWindow}(), fill(nil, length(instances(Cursor))),
            _cocoa_view_class(), _cocoa_window_class(), _cocoa_window_delegate_class(),
            _objc_constant(FOUNDATION, :NSDefaultRunLoopMode),
            _objc_constant(APPKIT, :NSPasteboardTypeString), NSPoint(0, 0), false,
            Dict{UInt64,Tuple{id,FileDialog}}())
        backend.run_loop_mode == nil && error("could not find the run loop mode of the window system")
        COCOA[] = backend
        started = false
        try
        backend.delegate = _objc_new(_cocoa_application_delegate_class())
        @msg Cvoid application "setDelegate:" id => backend.delegate

        # A key that is held normally repeats; by default macOS shows a
        # choice of accented letters instead.
        defaults = @msg id _objc_class("NSDictionary") "dictionaryWithObject:forKey:" #=
            =# id => (@msg id _objc_class("NSNumber") "numberWithBool:" BOOL => NO) #=
            =# id => _nsstring("ApplePressAndHoldEnabled")
        @msg Cvoid (@msg id _objc_class("NSUserDefaults") "standardUserDefaults") #=
            =# "registerDefaults:" id => defaults

        # Let the application finish launching, which also builds the menu
        # bar; the delegate stops the loop again right away.
        running = @msg id _objc_class("NSRunningApplication") "currentApplication"
        if (@msg BOOL running "isFinishedLaunching") == NO
            @msg Cvoid application "run"
        end
        started = true
        return backend
        finally
            started || _stop!(backend, platform)
        end
    end
end

_vulkan_extensions(::CocoaBackend) = ["VK_KHR_surface", "VK_EXT_metal_surface"]

# macOS has a double-click time, in seconds, and no distance.
function _double_click(::CocoaBackend)
    seconds = @msg Cdouble _objc_class("NSEvent") "doubleClickInterval"
    time = isfinite(seconds) && 0 < seconds < 60 ? round(Int64, seconds * 1e9) : DOUBLE_CLICK_TIME
    return (time, DOUBLE_CLICK_DISTANCE)
end

# The next event if there is one before `date`, taken off the queue.
_cocoa_next_event(backend::CocoaBackend, date::id) =
    @msg id backend.application "nextEventMatchingMask:untilDate:inMode:dequeue:" #=
        =# Culong => NSEventMaskAny id => date id => backend.run_loop_mode BOOL => YES

function _cocoa_send_event(backend::CocoaBackend, event::id)
    application = backend.application
    # macOS does not pass on the release of a key while Command is held. GLFW
    # watches for those with an event monitor and hands them to the window;
    # this is the same, done where the event is fetched. It misses the ones
    # that AppKit fetches itself, while a window is being resized or a menu is
    # open; such a key reads as held until it is next pressed or the window
    # loses the keyboard.
    if (@msg Culong event "type") == NSEventTypeKeyUp &&
       (@msg Culong event "modifierFlags") & NSEventModifierFlagCommand != 0
        key_window = @msg id application "keyWindow"
        key_window == nil || @msg Cvoid key_window "sendEvent:" id => event
    end
    # While the user drags the edge of a window or holds a menu open, this
    # does not return. Let other threads collect garbage meanwhile; the
    # methods above are still called.
    send_event = _objc_selector("sendEvent:")
    @ccall gc_safe = true libobjc.objc_msgSend(application::id, send_event::id, event::id)::Cvoid
    return
end

# (_glfwPollEventsCocoa and _glfwWaitEventsCocoa)
function _process_events!(backend::CocoaBackend, platform::Platform; block::Bool)
    @autoreleasepool begin
        if block
            application, mode = backend.application, backend.run_loop_mode
            next_event = _objc_selector("nextEventMatchingMask:untilDate:inMode:dequeue:")
            future = @msg id _objc_class("NSDate") "distantFuture"
            event = @ccall gc_safe = true libobjc.objc_msgSend(application::id, next_event::id,
                NSEventMaskAny::Culong, future::id, mode::id, YES::BOOL)::id
            event == nil || _cocoa_send_event(backend, event)
        end
        past = @msg id _objc_class("NSDate") "distantPast"
        while true
            event = _cocoa_next_event(backend, past)
            event == nil && break
            _cocoa_send_event(backend, event)
        end
        _cocoa_relock!(backend)
    end
    return
end

# A window that has the keyboard back is locked again if the application still
# wants that, as soon as no mouse button is down: a button that is down is
# usually the click that brought the window back, and taking the pointer from
# under it would spoil a drag of the title bar. That click, press and
# release, is left out by `_post!`, as the lock is wanted and not in effect.
# The buttons are asked of the system, because the release of a click on the
# title bar never reaches the view.
function _cocoa_relock!(backend::CocoaBackend)
    for w in values(backend.windows)
        (w.lock_wanted && !w.locked) || continue
        (@msg BOOL w.window "isKeyWindow") != NO || continue
        (@msg Culong _objc_class("NSEvent") "pressedMouseButtons") == 0 || continue
        _cocoa_lock!(backend, w)
    end
    return
end

# May be called from any thread.
function _wake(backend::CocoaBackend)
    @autoreleasepool _cocoa_post_empty_event(backend.application)
    return
end

function _stop!(backend::CocoaBackend, platform::Platform)
    @autoreleasepool begin
        # File dialogs that are still open go too.
        for (panel, _) in collect(values(backend.panels))
            @msg Cvoid panel "cancel:" id => nil
        end
        @msg Cvoid backend.application "setDelegate:" id => nil
        _objc_release(backend.delegate)
        backend.delegate = nil
        foreach(_objc_release, backend.cursors)
        fill!(backend.cursors, nil)
    end
    COCOA[] = nothing
    return
end

# (createNativeWindow and _glfwCreateWindowCocoa, for an ordinary window:
# with a title bar, resizable, shown and given the keyboard)
function _create_window!(backend::CocoaBackend, platform::Platform, request::Request)
    @autoreleasepool begin
        delegate = _objc_new(backend.window_delegate_class)
        if delegate == nil
            request.error = "could not create a window: no delegate"
            return
        end
        style = NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskTitled |
                NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
        window = @msg id (@msg id backend.window_class "alloc") #=
            =# "initWithContentRect:styleMask:backing:defer:" #=
            =# NSRect => NSRect(0, 0, request.width, request.height) Culong => style #=
            =# Culong => NSBackingStoreBuffered BOOL => NO
        if window == nil
            _objc_release(delegate)
            request.error = "could not create a window"
            return
        end
        @msg Cvoid window "center"
        backend.cascade = @msg NSPoint window "cascadeTopLeftFromPoint:" NSPoint => backend.cascade
        @msg Cvoid window "setCollectionBehavior:" Culong =>
            (NSWindowCollectionBehaviorFullScreenPrimary | NSWindowCollectionBehaviorManaged)

        # A program that is not in an application bundle gets no Dock icon
        # and no menu bar unless it asks. It asks while it has windows, see
        # `_destroy_window!`.
        isempty(backend.windows) && @msg BOOL backend.application "setActivationPolicy:" #=
            =# Clong => NSApplicationActivationPolicyRegular
        view = _objc_new(backend.view_class)
        w = CocoaWindow(window, view, delegate, request.inbox::Inbox, nil, nil, nil,
                        fill(false, _BUTTON_COUNT), 0.0, 0.0, 0.0, 0.0, 0.0,
                        false, (0.0, 0.0, 0.0, 0.0), 0, false, false, false, 0.0, 0.0)
        backend.windows[window] = backend.views[view] = backend.delegates[delegate] = w
        @msg Cvoid view "updateTrackingAreas"

        @msg Cvoid window "setContentView:" id => view
        # Files and text can be dropped on it. (registerForDraggedTypes: in _glfwCreateWindowCocoa)
        dragged = @msg id _objc_class("NSArray") "array"
        for type in (:NSPasteboardTypeFileURL, :NSPasteboardTypeURL, :NSPasteboardTypeString)
            name = _objc_constant(APPKIT, type)
            name == nil || (dragged = @msg id dragged "arrayByAddingObject:" id => name)
        end
        @msg Cvoid view "registerForDraggedTypes:" id => dragged
        @msg BOOL window "makeFirstResponder:" id => view
        @msg Cvoid window "setTitle:" id => _nsstring(request.title)
        isempty(request.icon) || _cocoa_set_icon(backend, last(request.icon))     # the largest
        @msg Cvoid window "setDelegate:" id => delegate
        @msg Cvoid window "setAcceptsMouseMovedEvents:" BOOL => YES
        @msg Cvoid window "setRestorable:" BOOL => NO
        @msg Cvoid window "setTabbingMode:" Clong => NSWindowTabbingModeDisallowed
        _cocoa_update_size!(w)

        # Show it and make this the application in front.
        @msg Cvoid window "orderFront:" id => nil
        @msg Cvoid backend.application "activateIgnoringOtherApps:" BOOL => YES
        @msg Cvoid window "makeKeyAndOrderFront:" id => nil
        if request.maximized
            # As the green button does: to the screen's visible frame, and
            # back to the size it was made with.
            @msg Cvoid window "zoom:" id => nil
            _cocoa_update_size!(w)
        end
        w.inside = _cocoa_mouse_inside(w)
        request.handle = window
    end
    return
end

# (_glfwDestroyWindowCocoa)
function _destroy_window!(backend::CocoaBackend, platform::Platform, handle::Ptr{Cvoid})
    w = get(backend.windows, handle, nothing)
    w === nothing && return
    @autoreleasepool begin
        # Give the mouse back first: once the delegate is gone, nothing would.
        w.lock_wanted = false
        _cocoa_unlock!(backend, w, nothing)
        @msg Cvoid w.window "orderOut:" id => nil
        @msg Cvoid w.window "setDelegate:" id => nil
        delete!(backend.windows, w.window)
        delete!(backend.views, w.view)
        delete!(backend.delegates, w.delegate)
        _objc_release(w.delegate)
        if w.tracking_area != nil
            @msg Cvoid w.view "removeTrackingArea:" id => w.tracking_area
            _objc_release(w.tracking_area)
            w.tracking_area = nil
        end
        _objc_release(w.view)
        # A window releases itself when it is closed.
        @msg Cvoid w.window "close"
        # Events are only looked at while there is a window. Without one, a
        # Dock icon and a menu bar would be there and not respond, and macOS
        # would call the program stuck; so give them up until the next window.
        isempty(backend.windows) && @msg BOOL backend.application "setActivationPolicy:" #=
            =# Clong => NSApplicationActivationPolicyAccessory
    end
    # Let Cocoa catch up before returning, as GLFW does.
    _process_events!(backend, platform; block = false)
    return
end

# Give the view a Metal layer and hand that layer to Vulkan. This is done here
# rather than by the caller because only the main thread may touch the view.
# (_glfwCreateWindowSurfaceCocoa)
function _create_surface!(backend::CocoaBackend, request::Request)
    w = get(backend.windows, request.handle, nothing)
    if w === nothing
        request.error = "could not create a Vulkan surface: the window is gone"
        return
    end
    @autoreleasepool begin
        Libdl.dlopen(QUARTZ_CORE)       # where CAMetalLayer lives
        class = _objc_class("CAMetalLayer")
        layer = class == nil ? nil : (@msg id class "layer")
        if layer == nil
            request.error = "could not give the window a Metal layer to draw to"
            return
        end
        @msg Cvoid layer "setContentsScale:" Cdouble => (@msg Cdouble w.window "backingScaleFactor")
        @msg Cvoid w.view "setLayer:" id => layer
        @msg Cvoid w.view "setWantsLayer:" BOOL => YES
        w.layer = layer         # the view keeps it alive

        # Looked up through the instance, as GLFW does, rather than assumed to
        # be a function of the Vulkan library.
        create = _vk_function_or_null(request.vk::VulkanFunctions, :vkCreateMetalSurfaceEXT)
        if create == C_NULL
            request.error = "could not create a Vulkan surface: the instance has no VK_EXT_metal_surface"
            return
        end
        _vk_create_surface!(request, vkCreateMetalSurfaceEXT,
                            @vkstruct VkMetalSurfaceCreateInfoEXT(pLayer = layer))
    end
    return
end

# 32-bit pixels, little-endian, the top byte not looked at: B G R X in memory.
const kCGImageAlphaNoneSkipFirst = UInt32(6)
const kCGBitmapByteOrder32Little = UInt32(2 << 12)
const kCGRenderingIntentDefault = Int32(0)
const kCGImageAlphaLast = UInt32(3)                 # R G B A, alpha not multiplied in

# A window's icon. Windows have none of their own here: it is the
# application's, in the Dock and the application switcher, for as long as the
# application runs. Called inside an autorelease pool.
function _cocoa_set_icon(backend::CocoaBackend, pixels::Matrix{RGBA{N0f8}})
    height, width = size(pixels)
    bytes = Vector{UInt8}(undef, 4 * width * height)  # the top row first
    for y in 1:height, x in 1:width
        pixel = pixels[y, x]
        at = 4 * ((y - 1) * width + x - 1)
        bytes[at + 1], bytes[at + 2] = reinterpret(pixel.r), reinterpret(pixel.g)
        bytes[at + 3], bytes[at + 4] = reinterpret(pixel.b), reinterpret(pixel.alpha)
    end
    data = ccall((:CFDataCreate, CORE_FOUNDATION), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{UInt8}, Clong),
                 C_NULL, bytes, length(bytes))                        # a copy
    provider = ccall((:CGDataProviderCreateWithCFData, CORE_GRAPHICS), Ptr{Cvoid}, (Ptr{Cvoid},), data)
    space = ccall((:CGColorSpaceCreateWithName, CORE_GRAPHICS), Ptr{Cvoid}, (Ptr{Cvoid},),
                  _objc_constant(CORE_GRAPHICS, :kCGColorSpaceSRGB))
    image = ccall((:CGImageCreate, CORE_GRAPHICS), Ptr{Cvoid},
                  (Csize_t, Csize_t, Csize_t, Csize_t, Csize_t, Ptr{Cvoid}, UInt32, Ptr{Cvoid},
                   Ptr{Cdouble}, Bool, Int32),
                  width, height, 8, 32, 4 * width, space, kCGImageAlphaLast, provider,
                  C_NULL, true, kCGRenderingIntentDefault)
    space == C_NULL || ccall((:CGColorSpaceRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), space)
    provider == C_NULL || ccall((:CGDataProviderRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), provider)
    data == C_NULL || ccall((:CFRelease, CORE_FOUNDATION), Cvoid, (Ptr{Cvoid},), data)
    image == C_NULL && return
    icon = @msg id (@msg id _objc_class("NSImage") "alloc") #=
        =# "initWithCGImage:size:" Ptr{Cvoid} => image NSSize => NSSize(width, height)
    ccall((:CGImageRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), image)
    icon == nil && return
    @msg Cvoid backend.application "setApplicationIconImage:" id => icon
    _objc_release(icon)
    return
end

# A frame drawn by the software renderer becomes the contents of the view's
# layer: a plain CALayer, which shows an image as it is given, stretched to
# the view until the next frame, of the new size, comes after a resize. The
# pixels are copied, as the renderer reuses its buffer for the next frame.
function _show_pixels!(backend::CocoaBackend, request::Request)
    w = get(backend.windows, request.handle, nothing)
    w === nothing && return         # closed in the meantime
    @autoreleasepool begin
        # The view may have a Metal layer: when no GPU would do, the window
        # was given one before the software renderer took over.
        metal = _objc_class("CAMetalLayer")
        if w.layer == nil || (metal != nil && (@msg BOOL w.layer "isKindOfClass:" id => metal) == YES)
            Libdl.dlopen(QUARTZ_CORE)
            layer = @msg id _objc_class("CALayer") "layer"
            if layer == nil
                request.error = "could not give the window a layer to show frames in"
                return
            end
            @msg Cvoid layer "setContentsScale:" Cdouble => (@msg Cdouble w.window "backingScaleFactor")
            @msg Cvoid layer "setOpaque:" BOOL => YES
            @msg Cvoid w.view "setLayer:" id => layer
            @msg Cvoid w.view "setWantsLayer:" BOOL => YES
            w.layer = layer         # the view keeps it alive
        end
        width, height = Int(request.width), Int(request.height)
        data = ccall((:CFDataCreate, CORE_FOUNDATION), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}, Clong),
                     C_NULL, request.pixels, 4 * width * height)
        provider = ccall((:CGDataProviderCreateWithCFData, CORE_GRAPHICS), Ptr{Cvoid}, (Ptr{Cvoid},), data)
        space = ccall((:CGColorSpaceCreateWithName, CORE_GRAPHICS), Ptr{Cvoid}, (Ptr{Cvoid},),
                      _objc_constant(CORE_GRAPHICS, :kCGColorSpaceSRGB))
        image = ccall((:CGImageCreate, CORE_GRAPHICS), Ptr{Cvoid},
                      (Csize_t, Csize_t, Csize_t, Csize_t, Csize_t, Ptr{Cvoid}, UInt32, Ptr{Cvoid},
                       Ptr{Cdouble}, Bool, Int32),
                      width, height, 8, 32, 4 * width, space,
                      kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little, provider,
                      C_NULL, false, kCGRenderingIntentDefault)
        space == C_NULL || ccall((:CGColorSpaceRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), space)
        provider == C_NULL || ccall((:CGDataProviderRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), provider)
        data == C_NULL || ccall((:CFRelease, CORE_FOUNDATION), Cvoid, (Ptr{Cvoid},), data)
        if image == C_NULL
            request.error = "could not make an image of the frame to show"
            return
        end
        # Without animation: a layer fades between old and new contents by default.
        transaction = _objc_class("CATransaction")
        @msg Cvoid transaction "begin"
        @msg Cvoid transaction "setDisableActions:" BOOL => YES
        @msg Cvoid w.layer "setContents:" id => image        # the layer keeps the image
        @msg Cvoid transaction "commit"
        # Shown now, rather than when the run loop next goes round: the task
        # that draws may be keeping this thread busy.
        @msg Cvoid transaction "flush"
        ccall((:CGImageRelease, CORE_GRAPHICS), Cvoid, (Ptr{Cvoid},), image)
    end
    return
end

# The system's cursor of each shape. (_glfwCreateStandardCursorCocoa)
function _cocoa_cursor(backend::CocoaBackend, cursor::Cursor)
    index = Int(cursor) + 1
    backend.cursors[index] == nil || return backend.cursors[index]
    class = _objc_class("NSCursor")
    object = nil
    # The arrows that resizing a window shows are not part of the public
    # interface; use them when they are there.
    private = cursor === Cursors.resize_horizontal ? "_windowResizeEastWestCursor" :
              cursor === Cursors.resize_vertical ? "_windowResizeNorthSouthCursor" : ""
    if !isempty(private) &&
       (@msg BOOL class "respondsToSelector:" id => _objc_selector(private)) != NO
        candidate = @msg id class "performSelector:" id => _objc_selector(private)
        if candidate != nil && (@msg BOOL candidate "isKindOfClass:" id => class) != NO
            object = candidate
        end
    end
    if object == nil
        object = cursor === Cursors.text ? (@msg id class "IBeamCursor") :
                 cursor === Cursors.hand ? (@msg id class "pointingHandCursor") :
                 cursor === Cursors.crosshair ? (@msg id class "crosshairCursor") :
                 cursor === Cursors.resize_horizontal ? (@msg id class "resizeLeftRightCursor") :
                 cursor === Cursors.resize_vertical ? (@msg id class "resizeUpDownCursor") :
                 (@msg id class "arrowCursor")
    end
    object == nil || @msg id object "retain"
    return backend.cursors[index] = object
end

# (_glfwSetCursorCocoa)
function _set_cursor!(backend::CocoaBackend, handle::Ptr{Cvoid}, cursor::Cursor)
    w = get(backend.windows, handle, nothing)
    w === nothing && return
    @autoreleasepool begin
        w.cursor = _cocoa_cursor(backend, cursor)
        _cocoa_mouse_inside(w) && _cocoa_show_cursor(w)
    end
    return
end

# The application wants the mouse locked, or no longer. It is locked now if
# the window has the keyboard, and otherwise when it gets it (see
# `_delegate_did_become_key`). (_glfwSetCursorModeCocoa)
function _set_mouse_lock!(backend::CocoaBackend, handle::Ptr{Cvoid}, inbox::Inbox, locked::Bool,
                          at::Tuple{Float64,Float64})
    w = get(backend.windows, handle, nothing)
    w === nothing && return
    @autoreleasepool begin
        w.lock_wanted = locked
        if !locked
            _cocoa_unlock!(backend, w, at)
        elseif (@msg BOOL w.window "isKeyWindow") != NO
            _cocoa_lock!(backend, w)
        end
    end
    return
end

# Tell the input method whether text is being entered and where the caret is.
# The view answers its questions (see `_view_first_rect`); all there is to do
# here is to say that the answers have changed.
function _set_text_input!(backend::CocoaBackend, handle::Ptr{Cvoid}, inbox::Inbox, active::Bool,
                          caret::NTuple{4,Float64})
    w = get(backend.windows, handle, nothing)
    w === nothing && return
    (w.text_input == active && w.caret == caret) && return
    @autoreleasepool begin
        stopped = w.text_input && !active
        w.text_input, w.caret = active, caret
        context = @msg id w.view "inputContext"
        context == nil && return
        if stopped
            # Whatever was being composed is abandoned.
            w.marked_length = 0
            @msg Cvoid context "discardMarkedText"
        else
            @msg Cvoid context "invalidateCharacterCoordinates"
        end
    end
    return
end

# (_glfwGetClipboardStringCocoa)
function _get_clipboard(backend::CocoaBackend, platform::Platform)
    @autoreleasepool begin
        pasteboard = @msg id _objc_class("NSPasteboard") "generalPasteboard"
        type = backend.pasteboard_type
        (pasteboard == nil || type == nil) && return ""
        types = @msg id pasteboard "types"
        (types == nil || (@msg BOOL types "containsObject:" id => type) == NO) && return ""
        return _string(@msg id pasteboard "stringForType:" id => type)
    end
end

# (_glfwSetClipboardStringCocoa)
function _set_clipboard!(backend::CocoaBackend, text::String)
    @autoreleasepool begin
        pasteboard = @msg id _objc_class("NSPasteboard") "generalPasteboard"
        type = backend.pasteboard_type
        (pasteboard == nil || type == nil) && return
        @msg Clong pasteboard "declareTypes:owner:" #=
            =# id => (@msg id _objc_class("NSArray") "arrayWithObject:" id => type) id => nil
        @msg BOOL pasteboard "setString:forType:" id => _nsstring(text) id => type
    end
    return
end

function _get_clipboard_paths(backend::CocoaBackend, platform::Platform)
    @autoreleasepool begin
        pasteboard = @msg id _objc_class("NSPasteboard") "generalPasteboard"
        pasteboard == nil && return String[]
        return _cocoa_dropped_files(pasteboard).paths
    end
end

# Files go on the pasteboard as file URLs, one item each, as the Finder puts
# them there; the text goes with the first.
function _set_clipboard_paths!(backend::CocoaBackend, paths::Vector{String}, text::String)
    @autoreleasepool begin
        pasteboard = @msg id _objc_class("NSPasteboard") "generalPasteboard"
        pasteboard == nil && return
        urls = @msg id _objc_class("NSMutableArray") "array"
        for path in paths
            url = @msg id _objc_class("NSURL") "fileURLWithPath:" id => _nsstring(path)
            url == nil || @msg Cvoid urls "addObject:" id => url
        end
        @msg Clong pasteboard "clearContents"
        @msg BOOL pasteboard "writeObjects:" id => urls
        type = backend.pasteboard_type
        if !isempty(text) && type != nil
            @msg Clong pasteboard "addTypes:owner:" #=
                =# id => (@msg id _objc_class("NSArray") "arrayWithObject:" id => type) id => nil
            @msg BOOL pasteboard "setString:forType:" id => _nsstring(text) id => type
        end
    end
    return
end

# ---------------------------------------------------------------------------
# The file dialog: an NSOpenPanel or NSSavePanel.
#
# It is shown with `beginWithCompletionHandler:`, which returns at once: the
# panel is then a window of the application like any other, which gets its
# events from the loop in `_process_events!`, and nothing waits for it. It is
# not a sheet of the window, which would keep the mouse and the keyboard from
# the window, and the window is to stay in use.
#
# When the user has answered, AppKit calls the completion handler, which is
# a block: what Objective-C makes of `^(NSModalResponse response) { ... }`.
# There is no compiler here to make one, so it is laid out by hand, as the
# ABI for blocks has it:
#
#     struct Block {
#         void *isa;                  // &_NSConcreteGlobalBlock
#         int flags;                  // BLOCK_IS_GLOBAL | BLOCK_HAS_SIGNATURE
#         int reserved;
#         void (*invoke)(struct Block *, NSModalResponse);
#         struct { unsigned long reserved, size; const char *signature; } *descriptor;
#         uint64_t serial;            // ours: which dialog it is for
#     };
#
# A global block is never copied or freed by the runtime, so AppKit calls it
# where it is, and `invoke` finds the dialog's number behind the header. Its
# memory is never freed either: nothing says when AppKit has let go of it,
# and it is 40 bytes for each dialog shown.

const BLOCK_IS_GLOBAL, BLOCK_HAS_SIGNATURE = Int32(1) << 28, Int32(1) << 30
const COCOA_BLOCK_SIZE, COCOA_BLOCK_SERIAL = 40, 32     # the block's size, and where the serial is in it
const NSModalResponseOK = Clong(1)
const UNIFORM_TYPE_IDENTIFIERS = "/System/Library/Frameworks/UniformTypeIdentifiers.framework/UniformTypeIdentifiers"
# What every block of ours has in common, made when first needed. Main thread only.
const COCOA_BLOCK_DESCRIPTOR = Ref{Ptr{Cvoid}}(C_NULL)

function _cocoa_panel_done end      # defined below; named here for `@cfunction`

# A block that calls `_cocoa_panel_done` with `serial`, whose class is at `isa`.
function _cocoa_panel_block(isa::Ptr{Cvoid}, serial::UInt64)
    if COCOA_BLOCK_DESCRIPTOR[] == C_NULL
        # A block that takes itself and a long, and returns nothing.
        signature = "v16@?0q8"
        text = Ptr{UInt8}(Libc.malloc(sizeof(signature) + 1))
        GC.@preserve signature unsafe_copyto!(text, pointer(signature), sizeof(signature))
        unsafe_store!(text, 0x00, sizeof(signature) + 1)
        descriptor = Ptr{Culong}(Libc.malloc(3 * sizeof(Culong)))
        unsafe_store!(descriptor, Culong(0), 1)
        unsafe_store!(descriptor, Culong(COCOA_BLOCK_SIZE), 2)
        unsafe_store!(Ptr{Ptr{UInt8}}(descriptor), text, 3)
        COCOA_BLOCK_DESCRIPTOR[] = descriptor
    end
    block = Libc.malloc(COCOA_BLOCK_SIZE)
    unsafe_store!(Ptr{Ptr{Cvoid}}(block), isa)
    unsafe_store!(Ptr{Int32}(block + 8), BLOCK_IS_GLOBAL | BLOCK_HAS_SIGNATURE)
    unsafe_store!(Ptr{Int32}(block + 12), Int32(0))
    unsafe_store!(Ptr{Ptr{Cvoid}}(block + 16), @cfunction(_cocoa_panel_done, Cvoid, (Ptr{Cvoid}, Clong)))
    unsafe_store!(Ptr{Ptr{Cvoid}}(block + 24), COCOA_BLOCK_DESCRIPTOR[])
    unsafe_store!(Ptr{UInt64}(block + COCOA_BLOCK_SERIAL), serial)
    return block
end

# The path of a file URL; "" if it has none.
function _cocoa_url_path(url::id)
    (url == nil || (@msg BOOL url "isFileURL") == NO) && return ""
    path = @msg Ptr{UInt8} url "fileSystemRepresentation"
    return path == C_NULL ? "" : unsafe_string(path)
end

# The completion handler of every panel: called by AppKit, on the main
# thread, when the panel `block` is for is closed, by the user or by `cancel:`.
function _cocoa_panel_done(block::Ptr{Cvoid}, response::Clong)::Cvoid
    try
        backend = COCOA[]
        backend === nothing && return
        entry = pop!(backend.panels, unsafe_load(Ptr{UInt64}(block + COCOA_BLOCK_SERIAL)), nothing)
        entry === nothing && return
        panel, dialog = entry
        @autoreleasepool begin
            paths = String[]
            if response == NSModalResponseOK
                if dialog.options.save
                    path = _cocoa_url_path(@msg id panel "URL")
                    isempty(path) || push!(paths, path)
                else
                    urls = @msg id panel "URLs"
                    for index in 0:(urls == nil ? -1 : Int(@msg Culong urls "count") - 1)
                        path = _cocoa_url_path(@msg id urls "objectAtIndex:" Culong => index)
                        isempty(path) || push!(paths, path)
                    end
                end
            end
            # Nothing comes of it if the window no longer waits for the
            # answer, as when the panel was closed with `cancel:`.
            _answer_file_dialog!(dialog.inbox, dialog.serial, paths)
            _objc_release(panel)
        end
    catch
    end
    return
end

_cocoa_responds(object::id, selector::String) =
    (@msg BOOL object "respondsToSelector:" id => _objc_selector(selector)) != NO

function _show_file_dialog!(backend::CocoaBackend, handle::Ptr{Cvoid}, dialog::FileDialog)
    options = dialog.options
    system = Libdl.dlopen("/usr/lib/libSystem.B.dylib"; throw_error = false)
    isa = system === nothing ? nothing : Libdl.dlsym(system, :_NSConcreteGlobalBlock; throw_error = false)
    isa === nothing && return
    @autoreleasepool begin
        panel = options.save ? (@msg id _objc_class("NSSavePanel") "savePanel") :
                               (@msg id _objc_class("NSOpenPanel") "openPanel")
        panel == nil && return
        if !options.save
            @msg Cvoid panel "setCanChooseFiles:" BOOL => (options.folders ? NO : YES)
            @msg Cvoid panel "setCanChooseDirectories:" BOOL => (options.folders ? YES : NO)
            @msg Cvoid panel "setAllowsMultipleSelection:" BOOL => (options.multiple ? YES : NO)
        end
        @msg Cvoid panel "setCanCreateDirectories:" BOOL => (options.save || options.folders ? YES : NO)
        if !isempty(options.title)
            # The title of a panel for opening is not shown; its message is.
            @msg Cvoid panel "setTitle:" id => _nsstring(options.title)
            @msg Cvoid panel "setMessage:" id => _nsstring(options.title)
        end
        if !isempty(options.folder)
            url = @msg id _objc_class("NSURL") "fileURLWithPath:isDirectory:" #=
                =# id => _nsstring(abspath(options.folder)) BOOL => YES
            url == nil || @msg Cvoid panel "setDirectoryURL:" id => url
        end
        options.save && !isempty(options.name) &&
            @msg Cvoid panel "setNameFieldStringValue:" id => _nsstring(options.name)
        _cocoa_allow_file_types!(panel, options)
        block = _cocoa_panel_block(isa, dialog.serial)
        backend.panels[dialog.serial] = (@msg(id, panel, "retain"), dialog)
        @msg Cvoid panel "beginWithCompletionHandler:" Ptr{Cvoid} => block
    end
    return
end

# The kinds of file the panel shows: those with the extensions the filters
# name, as content types where the system has those (macOS 11), as
# extensions before.
function _cocoa_allow_file_types!(panel::id, options::FileDialogOptions)
    extensions = _filter_extensions(options.filters)
    (isempty(extensions) || options.folders) && return
    list = @msg id _objc_class("NSMutableArray") "array"
    if _cocoa_responds(panel, "setAllowedContentTypes:")
        Libdl.dlopen(UNIFORM_TYPE_IDENTIFIERS; throw_error = false)
        class = _objc_class("UTType")
        class == nil && return
        for extension in extensions
            type = @msg id class "typeWithFilenameExtension:" id => _nsstring(extension)
            type == nil || @msg Cvoid list "addObject:" id => type
        end
        (@msg Culong list "count") == 0 || @msg Cvoid panel "setAllowedContentTypes:" id => list
    elseif _cocoa_responds(panel, "setAllowedFileTypes:")
        for extension in extensions
            @msg Cvoid list "addObject:" id => _nsstring(extension)
        end
        @msg Cvoid panel "setAllowedFileTypes:" id => list
    end
    return
end

function _hide_file_dialog!(backend::CocoaBackend, dialog::FileDialog)
    entry = get(backend.panels, dialog.serial, nothing)
    entry === nothing && return
    panel = entry[1]
    @autoreleasepool begin
        # Closes it as its Cancel button does, completion handler and all.
        @msg Cvoid panel "cancel:" id => nil
        # Should the handler only come later, the panel is at least gone.
        haskey(backend.panels, dialog.serial) && @msg Cvoid panel "orderOut:" id => nil
    end
    return
end
