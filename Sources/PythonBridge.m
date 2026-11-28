#import "PythonBridge.h"
#include <Python.h>

static PyStatus appendPath(PyConfig *config, NSString *path) {
    wchar_t *wide = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
    if (!wide) return PyStatus_Error("Cannot decode module path");
    PyStatus status = PyWideStringList_Append(&config->module_search_paths, wide);
    PyMem_RawFree(wide);
    return status;
}

// Called only on the main thread; interpreter is retained for the app lifetime.
NSString *JBPythonProbe(void) {
    if (![NSThread isMainThread]) return @"Python probe must run on the main thread.";
    static BOOL attempted = NO;
    static NSString *failure = nil;
    if (failure) return failure;
    if (!Py_IsInitialized()) {
        if (attempted) return failure ?: @"Python initialization failed.";
        attempted = YES;
        NSString *root = NSBundle.mainBundle.resourcePath;
        NSString *home = [root stringByAppendingPathComponent:@"python"];
        NSString *stdlib = [home stringByAppendingPathComponent:@"lib/python3.14"];
        NSString *packages = [root stringByAppendingPathComponent:@"app"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:[stdlib stringByAppendingPathComponent:@"encodings"]]) {
            failure = @"Python standard library is missing from the app bundle.";
            return failure;
        }
        PyPreConfig preconfig;
        PyPreConfig_InitIsolatedConfig(&preconfig);
        preconfig.utf8_mode = 1;
        PyStatus status = Py_PreInitialize(&preconfig);
        if (PyStatus_Exception(status)) {
            failure = [NSString stringWithFormat:@"Python pre-init: %s", status.err_msg ?: "unknown error"];
            return failure;
        }
        PyConfig config;
        PyConfig_InitIsolatedConfig(&config);
        config.buffered_stdio = 0;
        config.write_bytecode = 0;
        config.install_signal_handlers = 0;
        config.module_search_paths_set = 1;
        status = PyConfig_SetBytesString(&config, &config.home, home.fileSystemRepresentation);
        if (!PyStatus_Exception(status)) status = PyConfig_SetBytesString(&config, &config.program_name, "JomonBox");
        if (!PyStatus_Exception(status)) status = appendPath(&config, stdlib);
        if (!PyStatus_Exception(status)) status = appendPath(&config, [stdlib stringByAppendingPathComponent:@"lib-dynload"]);
        if (!PyStatus_Exception(status)) status = appendPath(&config, packages);
        if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
        if (PyStatus_Exception(status)) {
            failure = [NSString stringWithFormat:@"Python init: %s", status.err_msg ?: "unknown error"];
            PyConfig_Clear(&config);
            return failure;
        }
        PyConfig_Clear(&config);
    }
    PyObject *module = PyImport_ImportModule("probe");
    PyObject *function = module ? PyObject_GetAttrString(module, "probe_json") : NULL;
    PyObject *value = function ? PyObject_CallNoArgs(function) : NULL;
    NSString *result = nil;
    if (value && PyUnicode_Check(value)) {
        const char *utf8 = PyUnicode_AsUTF8(value);
        if (utf8) result = [NSString stringWithUTF8String:utf8];
    }
    if (!result && PyErr_Occurred()) PyErr_Print();
    Py_XDECREF(value);
    Py_XDECREF(function);
    Py_XDECREF(module);
    return result ?: @"Python probe failed. Check Xcode device logs.";
}
