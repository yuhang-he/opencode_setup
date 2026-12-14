#!/usr/bin/env python3
"""Prove a smolvm --cuda guest reaches a real GPU, and that data moves.

Run inside the guest. Uses the CUDA Driver API through ctypes, so it needs
no toolkit, no torch and no nvidia-smi (absent in a --cuda guest by design).

Why shaped this way: CUDA here is remoted, not passed through, so an exit
code proves nothing; and when the host cannot load libcuda the host side
answers with a CPU emulation device whose round trip also matches. The
device NAME plus a data round trip are the only meaningful assertions.
"""
import ctypes
import sys

SHIM = "/opt/smolvm-cuda/libcuda.so.1"
CPU_EMULATION_PREFIX = "smolvm CPU emulation"


def classify_device(name):
    if not name:
        return "none"
    if name.startswith(CPU_EMULATION_PREFIX):
        return "cpu_emulation"
    return "gpu"


def verdict(name, roundtrip_ok):
    kind = classify_device(name)
    if kind == "gpu" and roundtrip_ok:
        return "cuda_ok"
    if kind == "cpu_emulation":
        return "cpu_emulation_not_gpu"
    return "FAILED"


def main():
    try:
        lib = ctypes.CDLL(SHIM)
    except OSError as exc:
        print(f"load_shim -> FAILED {exc}")
        print("machine was likely started without --cuda, or guest is not glibc")
        print("device_kind=none")
        print("result=FAILED")
        return 1
    print(f"load_shim -> ok {SHIM}")

    rc = lib.cuInit(0)
    print("cuInit ->", rc)
    if rc != 0:
        print("device_kind=none")
        print("result=FAILED")
        return 1

    count = ctypes.c_int(-1)
    rc = lib.cuDeviceGetCount(ctypes.byref(count))
    print("cuDeviceGetCount ->", rc, "count =", count.value)

    buf = ctypes.create_string_buffer(128)
    rc = lib.cuDeviceGetName(buf, 128, 0)
    name = buf.value.decode(errors="replace")
    print("cuDeviceGetName ->", rc, "name =", name)

    ctx = ctypes.c_void_p()
    rc = lib.cuCtxCreate_v2(ctypes.byref(ctx), 0, 0)
    print("cuCtxCreate ->", rc)

    free, total = ctypes.c_size_t(), ctypes.c_size_t()
    rc = lib.cuMemGetInfo_v2(ctypes.byref(free), ctypes.byref(total))
    print("cuMemGetInfo ->", rc, "total MiB =", total.value // (1024 * 1024))

    n = 1024 * 1024
    src = (ctypes.c_ubyte * n)(*([7] * 16 + [0] * (n - 16)))
    dptr = ctypes.c_void_p()
    rc = lib.cuMemAlloc_v2(ctypes.byref(dptr), ctypes.c_size_t(n))
    print("cuMemAlloc   ->", rc)
    rc = lib.cuMemcpyHtoD_v2(dptr, src, ctypes.c_size_t(n))
    print("cuMemcpyHtoD ->", rc)
    dst = (ctypes.c_ubyte * n)()
    rc = lib.cuMemcpyDtoH_v2(dst, dptr, ctypes.c_size_t(n))
    print("cuMemcpyDtoH ->", rc)
    roundtrip_ok = list(dst[:16]) == [7] * 16
    print("roundtrip first 16 bytes match:", roundtrip_ok)
    lib.cuMemFree_v2(dptr)

    kind = classify_device(name)
    result = verdict(name, roundtrip_ok)
    print("device_named=", "ok" if kind == "gpu" else "no")
    print("data_roundtrip=", "ok" if roundtrip_ok else "no")
    print(f"device_kind={kind}")
    print(f"result={result}")
    return 0 if result == "cuda_ok" else 1


if __name__ == "__main__":
    sys.exit(main())
