#+build linux:android

package matchbox

/*
	Java (Android)
	==============
	What a phone offers only to Java (the system bars, the clipboard, links, a pad's vibrator, the character a key types)
	is called through Odin's vendor:android/java. Two things follow from calling it from the game's own thread:
	- that thread never returns to Java, so the JVM never frees the local references a call makes: every caller opens a
	  local frame (java.push_local_frame) and closes it on the way out, or a game typing for an hour fills the JVM's table
	- a Java exception comes back as a value, and log_java_exception logs what failed; nothing fails silently
	What only Android's UI thread may do (the system bars, the soft keyboard) goes through run_on_ui_thread, and runs a
	moment later, between that thread's own work
*/

import "base:runtime"
import java "vendor:android/java"

/*The activity, as Java sees it: a global reference native_app_glue holds for the app's life, so any thread may use it*/
@(private)
get_java_activity :: proc() -> ^java.Activity {
	return (^java.Activity)(mbi.app.activity.clazz)
}

/*Logs a Java call that threw. Call it inside the caller's local frame: the exception is one of its references*/
@(private)
log_java_exception :: proc(what:string, exception:^java.Throwable) {
	log_message(.Warning, "matchbox: %s failed: %s", what, java.exception_message(exception, context.temp_allocator))
}

/*
	Runs `task` on Android's UI thread, a moment later, with `data`. The task logs what fails and never hands an exception
	back: one returned from a proxy is thrown on the UI thread, where nothing catches it and the app is closed
*/
@(private)
run_on_ui_thread :: proc(task:proc(data:rawptr), data:rawptr, what:string) {
	Posted :: struct {
		task: proc(data:rawptr),
		data: rawptr,
	}
	run :: proc(posted:rawptr, method:^java.Method, args:^java.Array(java.Object)) -> (result:^java.Object, exception:^java.Throwable) {
		// Java routes Object's own methods (hashCode, toString) through a proxy too; only run is the task, and runs once
		if java.method_name(method) != "run" do return
		posted := (^Posted)(posted)
		posted.task(posted.data)
		free(posted, runtime.heap_allocator())
		return
	}

	if java.push_local_frame() != nil do return
	defer java.pop_local_frame_all()
	// The heap, not the frame's allocator: the UI thread reads it after this frame's memory is freed, and frees it itself
	posted := new_clone(Posted{task, data}, runtime.heap_allocator())
	runnable_class, exception := java.find_class("java/lang/Runnable")
	runnable:^java.Object
	if exception == nil do runnable, exception = java.proxy_new({runnable_class}, run, posted)
	if exception == nil do exception = java.Activity_runOnUiThread(get_java_activity(), (^java.Runnable)(runnable))
	if exception != nil {
		log_java_exception(what, exception)
		free(posted, runtime.heap_allocator())
	}
}
