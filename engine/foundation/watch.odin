package foundation

import "core:os"
import "core:time"

File_Watch :: struct {
	path:  string,
	mtime: time.Time,
	valid: bool,
}

watch_file :: proc(path: string) -> File_Watch {
	w := File_Watch{path = path}
	if mtime, err := os.last_write_time_by_name(path); err == nil {
		w.mtime = mtime
		w.valid = true
	}
	return w
}

watch_poll :: proc(w: ^File_Watch) -> bool {
	if w == nil || len(w.path) == 0 {return false}
	mtime, err := os.last_write_time_by_name(w.path)
	if err != nil {return false}
	if !w.valid {
		w.mtime = mtime
		w.valid = true
		return false
	}
	if mtime == w.mtime {return false}
	w.mtime = mtime
	return true
}
