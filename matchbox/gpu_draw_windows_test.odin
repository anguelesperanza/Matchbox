#+build windows

package matchbox

/*
	The NRI draw path's shaders on a real device: D3D12 on WARP, with NRI's validation on. Making a pipeline is where
	D3D12 checks a shader against the pipeline layout, so a register the layout does not have, or a vertex attribute the
	engine's vertices do not, fails here rather than in a game
*/

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"

@(private = "file")
start_gpu :: proc() -> (saved: Backend_State, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = mbi.backend
	mbi.gpu = {}
	mbi.gpu.callback_context = context
	if !create_gpu_device(.D3D12, software = true, validation = true) do return saved, false
	create_gpu_queue_and_frames()
	return saved, true
}

@(private = "file")
stop_gpu :: proc(saved: Backend_State) {
	destroy_gpu()
	mbi.backend = saved
	sync.mutex_unlock(&render_queue_lock)
}

/*
	One pipeline per shader: what a shader is checked against (the layout, the vertex attributes) is the same in every
	variant, and WARP compiles a pipeline slowly enough that the depth, blend and topology variants would take minutes
*/
@(private = "file")
make_pipeline :: proc(t: ^testing.T, program: ^Render_Pipeline, name: string) {
	stride := u32(size_of(Skinned_Vertex) if program.gpu.skinned else size_of(Lit_Vertex))
	key := Gpu_Pipeline_Key{program, stride, .TRANSPARENT, .ALPHA, .BACK, false, .RGBA8_SRGB, mbi.gpu_settings.depth_format, 4, {}}
	testing.expectf(t, get_gpu_pipeline(key) != nil, "%s: no pipeline", name)
}

@(test)
the_built_in_shaders_make_pipelines_on_nri :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return
	built_ins := [?]^Render_Pipeline{&mbi.pipeline, &mbi.lit_pipeline, &mbi.vertex_lit_pipeline, &mbi.skinned_pipeline, &mbi.skinned_lit_pipeline}
	for program in built_ins {
		testing.expect(t, len(program.gpu.vertex) > 0 && len(program.gpu.fragment) > 0, "a built-in has no bytecode")
		make_pipeline(t, program, "built-in")
	}
	testing.expect(t, len(mbi.gpu.draw.pipelines) > 0, "no pipelines were made")
}

/*Every optional shader, as a game would load it: its .pc.refl and the .pc.dxil D3D12 reads*/
@(test)
the_optional_shaders_make_pipelines_on_nri :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return
	pattern := strings.concatenate({#directory, "/optional/shaders/*.pc.refl"}, context.temp_allocator)
	reflections, _ := filepath.glob(pattern, context.temp_allocator)
	testing.expect(t, len(reflections) > 0, "no optional shaders found")
	for reflection_path in reflections {
		base := strings.trim_suffix(reflection_path, ".pc.refl")
		name := filepath.base(base)
		reflection_bytes, reflection_error := os.read_entire_file(reflection_path, context.allocator)
		bytecode, bytecode_error := os.read_entire_file(strings.concatenate({base, ".pc.dxil"}, context.temp_allocator), context.allocator)
		if !testing.expectf(t, reflection_error == nil && bytecode_error == nil, "%s: files missing", name) do continue
		program: Render_Pipeline
		message := create_gpu_program(&program, string(reflection_bytes), bytecode, lit = true, skinned = strings.has_suffix(name, "_skinned"))
		if testing.expectf(t, message == "", "%s: %s", name, message) {
			program.gpu.file = bytecode
			make_pipeline(t, &program, name)
			destroy_gpu_program(&program)
		} else {
			delete(bytecode)
		}
		delete(reflection_bytes)
	}
}
