#include "shim.h"

JSValue qjs_undefined(void) { return JS_UNDEFINED; }
JSValue qjs_null(void) { return JS_NULL; }
JSValue qjs_exception(void) { return JS_EXCEPTION; }
JSValue qjs_new_bool(JSContext *ctx, int v) { return JS_NewBool(ctx, v != 0); }
JSValue qjs_new_int32(JSContext *ctx, int32_t v) { return JS_NewInt32(ctx, v); }
JSValue qjs_new_int64(JSContext *ctx, int64_t v) { return JS_NewInt64(ctx, v); }
JSValue qjs_new_float64(JSContext *ctx, double v) { return JS_NewFloat64(ctx, v); }
int qjs_get_tag(JSValue v) { return JS_VALUE_GET_TAG(v); }
int32_t qjs_get_int(JSValue v) { return JS_VALUE_GET_INT(v); }
int qjs_get_bool(JSValue v) { return JS_VALUE_GET_BOOL(v); }
double qjs_get_float64(JSValue v) { return JS_VALUE_GET_FLOAT64(v); }
void *qjs_get_ptr(JSValue v) { return JS_VALUE_GET_PTR(v); }
int qjs_is_exception(JSValue v) { return JS_IsException(v) ? 1 : 0; }
int qjs_is_undefined(JSValue v) { return JS_IsUndefined(v) ? 1 : 0; }
int qjs_is_null(JSValue v) { return JS_IsNull(v) ? 1 : 0; }
int qjs_is_bool(JSValue v) { return JS_IsBool(v) ? 1 : 0; }
int qjs_is_number(JSValue v) { return JS_IsNumber(v) ? 1 : 0; }
int qjs_is_string(JSValue v) { return JS_IsString(v) ? 1 : 0; }
int qjs_is_object(JSValue v) { return JS_IsObject(v) ? 1 : 0; }
int qjs_is_function(JSContext *ctx, JSValue v) { return JS_IsFunction(ctx, v) ? 1 : 0; }
int qjs_is_array(JSValue v) { return JS_IsArray(v) ? 1 : 0; }
JSValue qjs_dup_value(JSContext *ctx, JSValue v) { return JS_DupValue(ctx, v); }
void qjs_free_value(JSContext *ctx, JSValue v) { JS_FreeValue(ctx, v); }
size_t qjs_sizeof_jsvalue(void) { return sizeof(JSValue); }

JSClassID qjs_new_class_id(JSRuntime *rt) {
    JSClassID id = 0;
    JS_NewClassID(rt, &id);
    return id;
}

int qjs_register_class(JSRuntime *rt, JSClassID id, const char *name,
                       void (*finalizer)(JSRuntime *, JSValue)) {
    JSClassDef def;
    memset(&def, 0, sizeof(def));
    def.class_name = name;
    def.finalizer = finalizer;
    return JS_NewClass(rt, id, &def);
}

JSValue qjs_new_cfunction_data(JSContext *ctx,
    JSValue (*fn)(JSContext *, JSValue, int, JSValue *, int, JSValue *),
    const char *name, int length, int magic, int data_len,
    JSValueConst *data) {
    return JS_NewCFunctionData2(ctx, fn, name, length, magic, data_len, data);
}

JSValue qjs_throw_error(JSContext *ctx, const char *msg) {
    JSValue err = JS_NewError(ctx);
    if (JS_IsException(err))
        return err;
    JS_SetPropertyStr(ctx, err, "message", JS_NewString(ctx, msg));
    return JS_Throw(ctx, err);
}

int qjs_define_getset(JSContext *ctx, JSValueConst obj, const char *name,
                      JSValue getter, JSValue setter, int flags) {
    JSAtom atom = JS_NewAtom(ctx, name);
    if (atom == JS_ATOM_NULL) {
        JS_FreeValue(ctx, getter);
        JS_FreeValue(ctx, setter);
        return -1;
    }
    int r = JS_DefinePropertyGetSet(ctx, obj, atom, getter, setter, flags);
    JS_FreeAtom(ctx, atom);
    return r;
}
