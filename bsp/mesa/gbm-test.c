#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define REQUIRE(expr) do { if (!(expr)) { fprintf(stderr, "failed %s\n", #expr); return 1; } } while (0)

int main(void)
{
    int fd = open("/dev/dri/renderD128", O_RDWR);
    REQUIRE(fd >= 0);
    struct gbm_device *device = gbm_create_device(fd);
    REQUIRE(device);
    REQUIRE(gbm_device_is_format_supported(device, GBM_FORMAT_XRGB8888,
                                           GBM_BO_USE_RENDERING));
    REQUIRE(!gbm_device_is_format_supported(device, GBM_FORMAT_XRGB8888,
                                            GBM_BO_USE_RENDERING | GBM_BO_USE_CURSOR));

    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, device, NULL);
    REQUIRE(display != EGL_NO_DISPLAY);
    REQUIRE(eglInitialize(display, NULL, NULL));
    REQUIRE(eglBindAPI(EGL_OPENGL_ES_API));
    const EGLint attrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    EGLContext ctx = eglCreateContext(display, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, attrs);
    REQUIRE(ctx != EGL_NO_CONTEXT);
    REQUIRE(eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx));
    const GLubyte *renderer = glGetString(GL_RENDERER);
    REQUIRE(renderer && strcmp((const char *)renderer, "Apple M1 (G13G A0)") == 0);
    printf("GBM backend %s, GLES renderer %s\n", gbm_device_get_backend_name(device), renderer);
    REQUIRE(eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT));
    REQUIRE(eglDestroyContext(display, ctx));
    REQUIRE(eglTerminate(display));
    gbm_device_destroy(device);
    close(fd);
    return 0;
}
