#ifndef CORONET_JSVM_SHIM_H
#define CORONET_JSVM_SHIM_H

#include "../vendor/quickjs/quickjs.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Static-inline QuickJS helpers exposed as real symbols. */
JSValue qjs_undefined(void);
JSValue qjs_null(void);
JSValue qjs_exception(void);
JSValue qjs_new_bool(JSContext *ctx, int v);
JSValue qjs_new_int32(JSContext *ctx, int32_t v);
JSValue qjs_new_int64(JSContext *ctx, int64_t v);
JSValue qjs_new_float64(JSContext *ctx, double v);
int qjs_get_tag(JSValue v);
int32_t qjs_get_int(JSValue v);
int qjs_get_bool(JSValue v);
double qjs_get_float64(JSValue v);
void *qjs_get_ptr(JSValue v);
int qjs_is_exception(JSValue v);
int qjs_is_undefined(JSValue v);
int qjs_is_null(JSValue v);
int qjs_is_bool(JSValue v);
int qjs_is_number(JSValue v);
int qjs_is_string(JSValue v);
int qjs_is_object(JSValue v);
int qjs_is_function(JSContext *ctx, JSValue v);
int qjs_is_array(JSValue v);
JSValue qjs_dup_value(JSContext *ctx, JSValue v);
void qjs_free_value(JSContext *ctx, JSValue v);
size_t qjs_sizeof_jsvalue(void);

/* Class registration wrappers (avoid importing JSClassDef layout). */
JSClassID qjs_new_class_id(JSRuntime *rt);
int qjs_register_class(JSRuntime *rt, JSClassID id, const char *name,
                       void (*finalizer)(JSRuntime *, JSValue));

/* Function definition wrappers. */
JSValue qjs_new_cfunction_data(JSContext *ctx,
    JSValue (*fn)(JSContext *, JSValue, int, JSValue *, int, JSValue *),
    const char *name, int length, int magic, int data_len,
    JSValueConst *data);

/* Throw a plain Error with the given message (takes ownership of message). */
JSValue qjs_throw_error(JSContext *ctx, const char *msg);

/* Define a getter/setter accessor property; consumes getter/setter. */
int qjs_define_getset(JSContext *ctx, JSValueConst obj, const char *name,
                      JSValueConst getter, JSValueConst setter, int flags);

#ifdef __cplusplus
}
#endif

#endif
