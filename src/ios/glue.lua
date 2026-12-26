--- The Objective-C code of an iOS app, compiled together with its launcher. It owns main (UIApplicationMain
--- with LdeAppDelegate and LdeSceneDelegate), keeps stdio flowing to the log of the system (os_log, plus the
--- original fd for `simctl launch --console-pty`), starts `lde_ios_run` on a 16 MB-stack thread after launch
--- and exits with its code. Lua reaches it through ffi.C: lde_ios_documents_dir and lde_ios_window_scene are
--- in the lde_sym table, and are also plain exported symbols so dlsym(RTLD_DEFAULT, ...) finds them.
return [==[
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <os/log.h>
#import <dispatch/dispatch.h>
#import <pthread.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import "lde_sym.h"

/* The Lua launcher beside this file. */
extern int lde_ios_run(int argc, char** argv);

static int ldeArgc;
static char** ldeArgv;
static char ldeDocumentsDir[4096];
static os_log_t ldeLog;

static void lde_init_documents_dir(void) {
	if (ldeDocumentsDir[0] != '\0') return;
	@autoreleasepool {
		NSArray<NSString*>* paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
		NSString* documents = paths.count > 0 ? paths[0] : nil;
		if (documents != nil) {
			const char* utf8 = documents.UTF8String;
			if (utf8 != NULL) {
				strncpy(ldeDocumentsDir, utf8, sizeof(ldeDocumentsDir) - 1);
				ldeDocumentsDir[sizeof(ldeDocumentsDir) - 1] = '\0';
			}
		}
	}
}

/* Absolute path of the app's Documents directory (UTF-8, static storage). */
const char* lde_ios_documents_dir(void) {
	if (ldeDocumentsDir[0] == '\0') lde_init_documents_dir();
	return ldeDocumentsDir;
}

static UIWindowScene* lde_find_window_scene(void) {
	for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
		if ([scene isKindOfClass:[UIWindowScene class]]) {
			return (UIWindowScene*)scene;
		}
	}
	return nil;
}

static void lde_lookup_scene(void* context) {
	UIWindowScene** out = (UIWindowScene**)context;
	*out = lde_find_window_scene();
}

/* The connected UIWindowScene, waiting up to timeoutSeconds for one to attach.
 * UIKit is only touched on the main queue; the Lua thread polls here. */
void* lde_ios_window_scene(double timeoutSeconds) {
	struct timespec start;
	clock_gettime(CLOCK_MONOTONIC, &start);
	double timeout = timeoutSeconds > 0 ? timeoutSeconds : 0;
	for (;;) {
		UIWindowScene* found = nil;
		if (pthread_main_np()) {
			found = lde_find_window_scene();
		} else {
			dispatch_sync_f(dispatch_get_main_queue(), &found, lde_lookup_scene);
		}
		if (found != nil) return (void*)found;
		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		double elapsed = (double)(now.tv_sec - start.tv_sec) + (double)(now.tv_nsec - start.tv_nsec) / 1e9;
		if (elapsed >= timeout) return NULL;
		usleep(20000);
	}
}

/* ── stdio forwarding ─────────────────────────────────────────────────────── */

struct lde_stream {
	int readFd;
	int originalFd;
};

static struct lde_stream ldeOutStream = { -1, -1 };
static struct lde_stream ldeErrStream = { -1, -1 };

static void lde_write_all(int fd, const char* data, ssize_t length) {
	ssize_t offset = 0;
	while (offset < length) {
		ssize_t written = write(fd, data + offset, (size_t)(length - offset));
		if (written <= 0) {
			if (written < 0 && errno == EINTR) continue;
			break;
		}
		offset += written;
	}
}

static void* lde_forward_thread(void* arg) {
	struct lde_stream* stream = (struct lde_stream*)arg;
	char chunk[4096];
	char line[8192];
	size_t lineLength = 0;
	for (;;) {
		ssize_t count = read(stream->readFd, chunk, sizeof(chunk));
		if (count <= 0) {
			if (count < 0 && errno == EINTR) continue;
			break;
		}
		/* Keep the original stream (stdout/stderr) so `simctl launch --console-pty`
		 * still shows the program's output verbatim. */
		lde_write_all(stream->originalFd, chunk, count);
		for (ssize_t i = 0; i < count; i++) {
			char c = chunk[i];
			if (c == '\n') {
				line[lineLength] = '\0';
				os_log_with_type(ldeLog, OS_LOG_TYPE_DEFAULT, "%{public}s", line);
				lineLength = 0;
			} else if (c != '\r') {
				if (lineLength + 1 >= sizeof(line)) {
					line[lineLength] = '\0';
					os_log_with_type(ldeLog, OS_LOG_TYPE_DEFAULT, "%{public}s", line);
					lineLength = 0;
				}
				line[lineLength++] = c;
			}
		}
	}
	if (lineLength > 0) {
		line[lineLength] = '\0';
		os_log_with_type(ldeLog, OS_LOG_TYPE_DEFAULT, "%{public}s", line);
	}
	/* Close the original fd last: the write end of the pipe closes when the
	 * process exits, ending this thread. */
	return NULL;
}

static void lde_start_forwarding(int targetFd, struct lde_stream* stream) {
	fflush(targetFd == STDOUT_FILENO ? stdout : stderr);
	int pipeFds[2];
	if (pipe(pipeFds) != 0) return;
	int original = dup(targetFd);
	if (original < 0) {
		close(pipeFds[0]);
		close(pipeFds[1]);
		return;
	}
	if (dup2(pipeFds[1], targetFd) < 0) {
		close(original);
		close(pipeFds[0]);
		close(pipeFds[1]);
		return;
	}
	close(pipeFds[1]);
	if (targetFd == STDOUT_FILENO) {
		setvbuf(stdout, NULL, _IOLBF, 0);
	} else {
		setvbuf(stderr, NULL, _IONBF, 0);
	}
	stream->readFd = pipeFds[0];
	stream->originalFd = original;
	pthread_t thread;
	pthread_attr_t attr;
	pthread_attr_init(&attr);
	pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
	if (pthread_create(&thread, &attr, lde_forward_thread, stream) != 0) {
		/* Could not start the forwarder: put the original fd back so output is
		 * not lost to a pipe nobody reads. */
		dup2(original, targetFd);
		close(original);
		close(pipeFds[0]);
		stream->readFd = -1;
		stream->originalFd = -1;
	}
	pthread_attr_destroy(&attr);
}

static void lde_install_stdio_forwarding(void) {
	if (ldeLog == NULL) ldeLog = os_log_create("@LOG_SUBSYSTEM@", "app");
	lde_start_forwarding(STDOUT_FILENO, &ldeOutStream);
	lde_start_forwarding(STDERR_FILENO, &ldeErrStream);
}

/* ── Lua entry on a big-stack secondary thread ────────────────────────────── */

static void* lde_lua_thread(void* unused) {
	(void)unused;
	int code = lde_ios_run(ldeArgc, ldeArgv);
	fflush(NULL);
	/* The exit code also goes to the unified log: `simctl launch` does not
	 * report the app's exit status, so tests read this line back with `log show`. */
	os_log_with_type(ldeLog, OS_LOG_TYPE_DEFAULT, "@LABEL@: exit code %d", code);
	/* The forwarder threads read the pipes and log each line; give them a
	 * moment to drain the last output before the process goes away. */
	usleep(200000);
	_exit(code);
	return NULL;
}

static void lde_start_lua_thread(void) {
	pthread_t thread;
	pthread_attr_t attr;
	pthread_attr_init(&attr);
	/* Lua's parser and programs can recurse deeply; keep well above the 8 MB
	 * iOS main-thread stack. */
	pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
	int result = pthread_create(&thread, &attr, lde_lua_thread, NULL);
	pthread_attr_destroy(&attr);
	if (result == 0) {
		pthread_detach(thread);
	} else {
		os_log_with_type(ldeLog, OS_LOG_TYPE_ERROR, "@LABEL@: failed to start the Lua thread (%d)", result);
	}
}

/* ── Application and scene delegates ──────────────────────────────────────── */

@interface LdeAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation LdeAppDelegate

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
	(void)application;
	(void)launchOptions;
	lde_init_documents_dir();
	lde_start_lua_thread();
	return YES;
}

@end

/* The scene delegate creates NO window: winit-ios creates a UIWindow for the
 * scene once the Lua program asks for it. UIKit only needs the class to exist
 * so it is recorded as the scene's delegate. */
@interface LdeSceneDelegate : UIResponder <UISceneDelegate>
@end

@implementation LdeSceneDelegate
@end

/* ── Symbol registration for ffi.C ────────────────────────────────────────── */

static void lde_ios_register_symbols(void) {
	static const lde_sym_entry entries[] = {
		{ "lde_ios_documents_dir", (void*)lde_ios_documents_dir },
		{ "lde_ios_window_scene", (void*)lde_ios_window_scene },
	};
	static lde_sym_table table = { entries, 2, NULL };
	lde_sym_register(&table);
}

int main(int argc, char** argv) {
	ldeArgc = argc;
	ldeArgv = argv;
	lde_ios_register_symbols();
	lde_init_documents_dir();
	lde_install_stdio_forwarding();
	@autoreleasepool {
		return UIApplicationMain(argc, argv, nil, NSStringFromClass([LdeAppDelegate class]));
	}
}
]==]
