package shader

import "core:log"
import "core:os"
import "core:strings"

SHADER_DIR :: "engine/graphics/shader/"
TARGET_ENV :: "vulkan1.4"
TARGET_ENV_FLAG :: "--target-env=" + TARGET_ENV

Job :: struct {
	name:    string,
	source:  string,
	output:  string,
	defines: []string,
}

JOBS := [?]Job {
	{name = "main.vert", source = "vertexShader.vert", output = "vert.spv"},
	{name = "main.frag", source = "fragmentShader.frag", output = "frag.spv"},
	{name = "compute_probe", source = "compute_probe.comp", output = "compute_probe.spv"},
	{name = "physics_brute", source = "physics_brute.comp", output = "physics_brute.spv"},
	{name = "physics_tree", source = "physics_tree.comp", output = "physics_tree.spv"},
	{name = "instance_pack", source = "instance_pack.comp", output = "instance_pack.spv"},
	{name = "tree_build_0", source = "tree_build.comp", output = "tree_build_0.spv", defines = []string{"TREE_BUILD_STAGE=0"}},
	{name = "tree_build_1", source = "tree_build.comp", output = "tree_build_1.spv", defines = []string{"TREE_BUILD_STAGE=1"}},
	{name = "tree_build_2", source = "tree_build.comp", output = "tree_build_2.spv", defines = []string{"TREE_BUILD_STAGE=2"}},
	{name = "tree_build_3", source = "tree_build.comp", output = "tree_build_3.spv", defines = []string{"TREE_BUILD_STAGE=3"}},
	{name = "tree_build_4", source = "tree_build.comp", output = "tree_build_4.spv", defines = []string{"TREE_BUILD_STAGE=4"}},
	{name = "tree_build_5", source = "tree_build.comp", output = "tree_build_5.spv", defines = []string{"TREE_BUILD_STAGE=5"}},
}

SOURCES := [?]string {
	"vertexShader.vert",
	"fragmentShader.frag",
	"compute_probe.comp",
	"physics_brute.comp",
	"physics_tree.comp",
	"instance_pack.comp",
	"tree_build.comp",
}

find :: proc(name: string) -> (job: Job, ok: bool) {
	for job in JOBS {
		if job.name == name {return job, true}
	}
	return {}, false
}

@(private)
target_env_flag :: proc() -> string {
	if env, ok := os.lookup_env("VULKAN_TARGET_ENV", context.temp_allocator); ok && len(env) > 0 {
		return strings.concatenate({"--target-env=", env}, context.temp_allocator)
	}
	return TARGET_ENV_FLAG
}

source_file_path :: proc(source: string) -> string {
	return strings.concatenate({SHADER_DIR, source}, context.temp_allocator)
}

output_path :: proc(job: Job) -> string {
	return strings.concatenate({SHADER_DIR, job.output}, context.temp_allocator)
}

glslc_available :: proc() -> bool {
	state, _, _, err := os.process_exec(
		os.Process_Desc{command = []string{"glslc", "--version"}},
		context.temp_allocator,
	)
	return err == nil && state.success
}

compile :: proc(job: Job) -> bool {
	return compile_to(job, output_path(job))
}

compile_to :: proc(job: Job, dst: string) -> bool {
	src := source_file_path(job.source)
	tmp := strings.concatenate({dst, ".tmp"}, context.temp_allocator)

	args := make([dynamic]string, 0, 4 + len(job.defines), context.temp_allocator)
	append(&args, "glslc")
	append(&args, target_env_flag())
	for define in job.defines {
		append(&args, strings.concatenate({"-D", define}, context.temp_allocator))
	}
	append(&args, src)
	append(&args, "-o")
	append(&args, tmp)

	_ = os.remove(tmp)
	state, _, stderr, err := os.process_exec(os.Process_Desc{command = args[:]}, context.temp_allocator)
	if err != nil {
		log.errorf("[SHADER] Cannot run glslc for %s: %v", job.name, err)
		return false
	}
	if !state.success {
		if len(stderr) > 0 {
			log.errorf("[SHADER] %s failed:\n%s", job.name, string(stderr))
		} else {
			log.errorf("[SHADER] %s failed (glslc exit %d)", job.name, state.exit_code)
		}
		_ = os.remove(tmp)
		return false
	}
	if rename_err := os.rename(tmp, dst); rename_err != nil {
		log.errorf("[SHADER] Cannot publish %s: %v", dst, rename_err)
		_ = os.remove(tmp)
		return false
	}
	return true
}

@(private)
staged_path :: proc(job: Job) -> string {
	return strings.concatenate({output_path(job), ".staged"}, context.temp_allocator)
}

compile_source :: proc(source: string) -> (compiled, failed: int) {
	for job in JOBS {
		if job.source != source {continue}
		_ = os.remove(staged_path(job))
		if !compile_to(job, staged_path(job)) {failed += 1}
	}
	if failed > 0 {
		for job in JOBS {
			if job.source == source {_ = os.remove(staged_path(job))}
		}
		return 0, failed
	}
	for job in JOBS {
		if job.source != source {continue}
		if os.rename(staged_path(job), output_path(job)) == nil {
			compiled += 1
		} else {
			failed += 1
			_ = os.remove(staged_path(job))
		}
	}
	return
}
