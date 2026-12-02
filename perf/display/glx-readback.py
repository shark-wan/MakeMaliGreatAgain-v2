# Create a visible Xwayland window, render and swap two frames, and verify GL pixels.
import ctypes as c
import os
import time


GLX_X_RENDERABLE = 0x8012
GLX_DRAWABLE_TYPE = 0x8010
GLX_WINDOW_BIT = 1
GLX_DOUBLEBUFFER = 5
GLX_RENDER_TYPE = 0x8011
GLX_RGBA_BIT = 1
GLX_VISUAL_ID = 0x800B
GLX_RGBA_TYPE = 0x8014
GL_COLOR_BUFFER_BIT = 0x4000
GL_RGBA = 0x1908
GL_UNSIGNED_BYTE = 0x1401
GL_RENDERER = 0x1F01


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def bind(library, name, result, *args):
    function = getattr(library, name)
    function.restype = result
    function.argtypes = args
    return function


def readback():
    x11 = c.CDLL("libX11.so.6")
    gl = c.CDLL("libGL.so.1")
    ptr, xid, integer = c.c_void_p, c.c_ulong, c.c_int
    intp = c.POINTER(integer)
    display = bind(x11, "XOpenDisplay", ptr, c.c_char_p)(None)
    require(display, "Could not open Plasma's Xwayland display.")
    screen = bind(x11, "XDefaultScreen", integer, ptr)(display)
    visual = bind(x11, "XDefaultVisual", ptr, ptr, integer)(display, screen)
    visual_id = bind(x11, "XVisualIDFromVisual", xid, ptr)(visual)

    choose_config = bind(gl, "glXChooseFBConfig", c.POINTER(ptr), ptr, integer, intp, intp)
    config_attr = bind(gl, "glXGetFBConfigAttrib", integer, ptr, ptr, integer, intp)
    attributes = (integer * 9)(GLX_X_RENDERABLE, 1, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT,
                               GLX_RENDER_TYPE, GLX_RGBA_BIT, GLX_DOUBLEBUFFER, 1, 0)
    count, value = integer(), integer()
    configurations = choose_config(display, screen, attributes, c.byref(count))
    require(configurations, "No double-buffered GLX window configuration.")
    config = None
    for index in range(count.value):
        if config_attr(display, configurations[index], GLX_VISUAL_ID, c.byref(value)) == 0 and value.value == visual_id:
            config = configurations[index]
            break
    bind(x11, "XFree", integer, ptr)(configurations)
    require(config, "No GLX configuration for the default Xwayland visual.")

    root = bind(x11, "XRootWindow", xid, ptr, integer)(display, screen)
    create_window = bind(x11, "XCreateSimpleWindow", xid, ptr, xid, integer, integer,
                         c.c_uint, c.c_uint, c.c_uint, xid, xid)
    window = create_window(display, root, 20, 20, 64, 64, 0, 0, 0)
    bind(x11, "XMapWindow", integer, ptr, xid)(display, window)
    sync = bind(x11, "XSync", integer, ptr, integer)
    sync(display, 0)
    # Let the window manager handle MapRequest before issuing the first swap.
    time.sleep(0.2)
    create_context = bind(gl, "glXCreateNewContext", ptr, ptr, ptr, integer, ptr, integer)
    context = create_context(display, config, GLX_RGBA_TYPE, None, 1)
    make_current = bind(gl, "glXMakeCurrent", integer, ptr, xid, ptr)
    require(context and make_current(display, window, context), "GLX context creation failed.")
    require(bind(gl, "glXIsDirect", integer, ptr, ptr)(display, context), "GLX context is indirect.")
    renderer = bind(gl, "glGetString", c.c_char_p, c.c_uint)(GL_RENDERER) or b""
    require(b"zink" in renderer.lower() and b"Mali-G615" in renderer, f"Unexpected GLX renderer: {renderer!r}")

    clear_color = bind(gl, "glClearColor", None, c.c_float, c.c_float, c.c_float, c.c_float)
    clear = bind(gl, "glClear", None, c.c_uint)
    read_pixels = bind(gl, "glReadPixels", None, integer, integer, integer, integer, c.c_uint, c.c_uint, ptr)
    error = bind(gl, "glGetError", c.c_uint)
    swap = bind(gl, "glXSwapBuffers", None, ptr, xid)
    for red, green in ((1, 0), (0, 1)):
        clear_color(red, green, 0, 1)
        clear(GL_COLOR_BUFFER_BIT)
        pixel = (c.c_ubyte * 4)()
        read_pixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel)
        expected = [255 * red, 255 * green, 0, 255]
        require(error() == 0 and list(pixel) == expected, f"GLX pixel {list(pixel)} differs from {expected}.")
        swap(display, window)
        sync(display, 0)

    make_current(display, 0, None)
    bind(gl, "glXDestroyContext", None, ptr, ptr)(display, context)
    bind(x11, "XDestroyWindow", integer, ptr, xid)(display, window)
    bind(x11, "XCloseDisplay", integer, ptr)(display)
    print(f"GLX_READBACK=PASS DISPLAY={os.environ['DISPLAY']} RENDERER={renderer.decode()}")


readback()
