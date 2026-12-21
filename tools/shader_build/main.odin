package main

import shader "engine:graphics/shader"
import "core:fmt"
import "core:os"

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 {
		compiled, failed := 0, 0
		for job in shader.JOBS {
			if shader.compile(job) {compiled += 1} else {failed += 1}
		}
		fmt.printfln("shaders: %d compiled, %d failed", compiled, failed)
		if failed > 0 {os.exit(1)}
		return
	}

	failed := 0
	for name in args {
		job, found := shader.find(name)
		if !found {
			fmt.eprintfln("unknown shader job %q", name)
			failed += 1
			continue
		}
		if !shader.compile(job) {failed += 1}
	}
	if failed > 0 {os.exit(1)}
}
