"""Dedicated isolated service child; bootstrap derived from the one-shot probe."""
import ctypes, json, os, struct, sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from ai_reference_probe import ProbeError, MAX_REPORT, validate_report

def lua_worker():
    # Parent launches this fixed entry point with cwd set to disposable src.
    src = Path.cwd()
    scratch = src.parent
    runtime = scratch / "runtime"
    if src.name != "src" or not (scratch / "reference-input.xml").is_file() or not (scratch / "private").is_dir():
        raise ProbeError("worker_directory")
    def stage(name):
        (scratch / "worker-stage.txt").write_text(name, encoding="ascii")
    stage("dll")
    # Check architecture before loading a DLL.
    dllpath = runtime / "lua51.dll"
    with dllpath.open("rb") as handle:
        if handle.read(2) != b"MZ":
            raise ProbeError("runtime_format")
        handle.seek(0x3C)
        offset = struct.unpack("<I", handle.read(4))[0]
        handle.seek(offset)
        if handle.read(4) != b"PE\0\0":
            raise ProbeError("runtime_format")
        machine = struct.unpack("<H", handle.read(2))[0]
    if machine != (0x8664 if ctypes.sizeof(ctypes.c_void_p) == 8 else 0x014C):
        raise ProbeError("runtime_architecture")
    with os.add_dll_directory(str(runtime)):
        dll = ctypes.CDLL(str(dllpath))
        def bind(name, result, *params):
            fn = getattr(dll, name)
            fn.restype, fn.argtypes = result, params
            return fn
        ptr, integer = ctypes.c_void_p, ctypes.c_int
        new = bind("luaL_newstate", ptr)
        libs = bind("luaL_openlibs", None, ptr)
        close = bind("lua_close", None, ptr)
        push = bind("lua_pushlstring", None, ptr, ctypes.c_char_p, ctypes.c_size_t)
        setfield = bind("lua_setfield", None, ptr, integer, ctypes.c_char_p)
        load = bind("luaL_loadfile", integer, ptr, ctypes.c_char_p)
        call = bind("lua_pcall", integer, ptr, integer, integer, integer)
        string = bind("lua_tolstring", ptr, ptr, integer, ctypes.POINTER(ctypes.c_size_t))
        state = new()
        if not state:
            raise ProbeError("runtime_state")
        try:
            libs(state)
            marker = b"reference-probe-v1"
            push(state, marker, len(marker))
            setfield(state, -10002, b"AI_REFERENCE_ISOLATED_WORKER")
            stage("lua")
            if load(state, b"Modules/AINativeServiceWorker.lua") or call(state, 0, 1, 0):
                raise ProbeError("lua_execution")
            length = ctypes.c_size_t()
            result = string(state, -1, ctypes.byref(length))
            if not result or not 0 < length.value <= MAX_REPORT:
                raise ProbeError("report_size")
            report = validate_report(json.loads(ctypes.string_at(result, length.value)))
        finally:
            stage("close")
            close(state)
    stage("report")
    with (scratch / "reference-result.json").open("x", encoding="utf-8") as out:
        json.dump(report, out, allow_nan=False)


if __name__=="__main__":
    lua_worker()
