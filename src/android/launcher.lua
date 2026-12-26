--- The C code of an Android app: a NativeActivity which runs the program's bundle. `@REGISTRATION@` is the
--- generated part, which makes the code linked into the app known to a Lua state.
return [==[
#include "android_native_app_glue.h"
#include <jni.h>
#include <android/log.h>
#include <unistd.h>
#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <string.h>

@REGISTRATION@
extern const unsigned char lde_bundle_start[];
extern const unsigned char lde_bundle_end[];

/* Where the fallback modules are, kept for the states the program makes for itself. */
static char lde_libdir[4096];

/* The program's modules, for a state the program makes for itself -- a worker thread's: the
 * bundle is run in the mode where it registers its modules and stops, so the state's `require`
 * finds what the program's does and its ffi.load finds the APK's native modules. Exported, so a
 * library finds it in the process. */
__attribute__((visibility("default")))
void lde_preload(lua_State* L)
{
	/* The registry lives in the process; re-registering is idempotent. */
	lde_register_all();
	if (lde_register(L) != 0) lua_pop(L, 1);
	if (lde_libdir[0] != '\0') {
		lua_pushstring(L, lde_libdir);
		lua_setglobal(L, "@LIBRARY_DIR_GLOBAL@");
	}
	lua_pushboolean(L, 1);
	lua_setglobal(L, "@PRELOAD_GLOBAL@");
	if (luaL_loadbuffer(L, (const char*)lde_bundle_start,
			(size_t)(lde_bundle_end - lde_bundle_start), "@bundle") != LUA_OK
		|| lua_pcall(L, 0, 0, 0) != LUA_OK) {
		__android_log_write(ANDROID_LOG_ERROR, "@LABEL@", lua_tostring(L, -1));
		lua_pop(L, 1);
	}
	lua_pushnil(L);
	lua_setglobal(L, "@PRELOAD_GLOBAL@");
}
/* The directory the package manager installed the APK's native libraries in, from
 * getApplicationInfo().nativeLibraryDir. Native modules are loaded from there. */
static void lde_push_native_library_dir(lua_State* L, struct android_app* app)
{
	JavaVM* vm = app->activity->vm;
	JNIEnv* env = NULL;
	if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) { lua_pushnil(L); return; }

	jobject activity = app->activity->clazz;
	jclass contextClass = (*env)->GetObjectClass(env, activity);
	jmethodID getInfo = (*env)->GetMethodID(env, contextClass, "getApplicationInfo",
		"()Landroid/content/pm/ApplicationInfo;");
	jobject info = getInfo ? (*env)->CallObjectMethod(env, activity, getInfo) : NULL;
	jstring dir = NULL;
	if (info != NULL) {
		jclass infoClass = (*env)->GetObjectClass(env, info);
		jfieldID field = (*env)->GetFieldID(env, infoClass, "nativeLibraryDir", "Ljava/lang/String;");
		if (field != NULL) dir = (jstring)(*env)->GetObjectField(env, info, field);
		(*env)->DeleteLocalRef(env, infoClass);
	}
	if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);

	if (dir != NULL) {
		const char* chars = (*env)->GetStringUTFChars(env, dir, NULL);
		lua_pushstring(L, chars);
		(*env)->ReleaseStringUTFChars(env, dir, chars);
		(*env)->DeleteLocalRef(env, dir);
	} else {
		lua_pushnil(L);
	}
	if (info != NULL) (*env)->DeleteLocalRef(env, info);
	(*env)->DeleteLocalRef(env, contextClass);
}

void android_main(struct android_app* app)
{
	/* ffi.C and modules resolve symbols through the registry, which must exist
	 * before the first lua_State is created. */
	lde_register_all();

	lua_State* L = luaL_newstate();
	if (L == NULL) { ANativeActivity_finish(app->activity); return; }

	luaL_openlibs(L);

	if (lde_register(L) != 0) {
		__android_log_write(ANDROID_LOG_ERROR, "@LABEL@", lua_tostring(L, -1));
		lua_pop(L, 1);
	}

	/* Native extensions are extracted beside the bundle by its loader, which
	 * writes relative to the process working directory. Android starts the
	 * process at "/", where an app cannot write; its own data directory is
	 * where the extracted .so files belong. */
	if (app->activity->internalDataPath != NULL) {
		chdir(app->activity->internalDataPath);
	}

	lua_pushlightuserdata(L, app);
	lua_setglobal(L, "@APP_GLOBAL@");
	lde_push_native_library_dir(L, app);
	if (lua_isstring(L, -1)) {
		strncpy(lde_libdir, lua_tostring(L, -1), sizeof(lde_libdir) - 1);
	}
	lua_setglobal(L, "@LIBRARY_DIR_GLOBAL@");

	if (luaL_loadbuffer(L, (const char*)lde_bundle_start,
			(size_t)(lde_bundle_end - lde_bundle_start), "@bundle") != LUA_OK
		|| lua_pcall(L, 0, 0, 0) != LUA_OK) {
		__android_log_write(ANDROID_LOG_ERROR, "@LABEL@", lua_tostring(L, -1));
	}

	/* The program's callbacks are Lua functions, gone with the state: the glue must not call
	 * them while the activity winds down below. */
	app->onAppCmd = NULL;
	app->onInputEvent = NULL;
	lua_close(L);

	/* Lua code may attach this thread to the VM for JNI calls; ART aborts the
	 * process if an attached native thread exits, so detach before returning. */
	JavaVM* vm = app->activity->vm;
	JNIEnv* env = NULL;
	if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) == JNI_OK) {
		(*vm)->DetachCurrentThread(vm);
	}

	/* Finishing pauses, stops and destroys the activity, and the glue's callbacks for each of
	 * those wait on this thread to take the command: it keeps taking them until the activity is
	 * destroyed. Returning first leaves the activity's main thread waiting forever, and the next
	 * launch is handed that frozen activity. */
	ANativeActivity_finish(app->activity);
	while (!app->destroyRequested) {
		struct android_poll_source* source = NULL;
		int events = 0;
		if (ALooper_pollOnce(-1, NULL, &events, (void**)&source) >= 0 && source != NULL) {
			source->process(app, source);
		}
	}
}
]==]
