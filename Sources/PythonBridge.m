#import "PythonBridge.h"
#include <Python.h>
#import <dispatch/dispatch.h>

static PyStatus appendPath(PyConfig *config, NSString *path) {
    wchar_t *wide = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
    if (!wide) return PyStatus_Error("Cannot decode module path");
    PyStatus status = PyWideStringList_Append(&config->module_search_paths, wide);
    PyMem_RawFree(wide);
    return status;
}

// All calls are serialized; release the GIL between calls so the UI and
// Python's internal threads are not blocked by the interpreter.
static NSString *initializePython(void) {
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
        PyEval_SaveThread();
    }
    return nil;
}

static NSString *callPython(const char *moduleName, const char *functionName, NSString *argument) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.jomonbox.app.python", DISPATCH_QUEUE_SERIAL);
    });
    __block NSString *answer;
    dispatch_sync(queue, ^{
        @autoreleasepool {
            NSString *failure = initializePython();
            if (failure) { answer = failure; return; }
            PyGILState_STATE gil = PyGILState_Ensure();
            PyObject *module = PyImport_ImportModule(moduleName);
            PyObject *function = module ? PyObject_GetAttrString(module, functionName) : NULL;
            PyObject *param = argument ? PyUnicode_FromString(argument.UTF8String) : NULL;
            PyObject *value = function ? (argument ? (param ? PyObject_CallOneArg(function, param) : NULL) : PyObject_CallNoArgs(function)) : NULL;
            NSString *result = nil;
            if (value && PyUnicode_Check(value)) {
                const char *utf8 = PyUnicode_AsUTF8(value);
                if (utf8) result = [NSString stringWithUTF8String:utf8];
            }
            if (PyErr_Occurred()) PyErr_Clear();
            Py_XDECREF(value);
            Py_XDECREF(param);
            Py_XDECREF(function);
            Py_XDECREF(module);
            PyGILState_Release(gil);
            answer = result ?: @"Python execution failed.";
        }
    });
    return answer;
}

NSString *JBPythonProbe(void) {
    return callPython("probe", "probe_json", nil);
}

NSString *JBResolveMedia(NSString *url) {
    return callPython("media_resolver", "resolve_json", url);
}

NSString *JBResolveCompactMedia(NSString *url) {
    return callPython("media_resolver", "resolve_compact_json", url);
}
