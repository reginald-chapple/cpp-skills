# Line-by-Line Memory & Lifetime Provenance Audit (`memory-safety-audit`)

Use this deterministic symbolic-tracing protocol whenever reviewing **uncompilable code snippets**, **incomplete header templates**, **math/simulation SoA & `std::mdspan` kernels**, or **`.NET` (`[LibraryImport]` / `C++/CLI`) boundary diffs**—or alongside mechanical gates before signing off a vertical slice.

## 1. Mandatory Handle Provenance Table (Emit Before Declaring Clean)

Do **not** eyeball snippets. Enumerate **every** non-owning view, pointer, reference, iterator, callback capture, or interop handle and verify that its **Backing Owner** strictly outlives and never reallocates/unpins across all uses:

| Non-Owning Handle / View | Decl Line | Backing Storage Owner | First Invalidating Event (Scope Exit / Resize / Reset / GC Unpin) | Last Use Line | Verdict |
| :--- | :---: | :--- | :--- | :---: | :---: |
| `std::mdspan M{buf.data(), r, c}` | `L14` | `std::vector<double> buf` (`L10`) | `buf.push_back(...)` at `L22` reallocates heap buffer! | `L27` | **BLOCKER (`UAF`)** |
| `auto step = [&] { use(cfg); }` | `L31` | Stack local `Config cfg` (`L29`) | `make_runner()` returns `step` at `L34` (`cfg` destroyed) | Async call | **BLOCKER (`Dangling [&]`)** |
| `fixed (double* p = arr)` | `L48` | Managed `double[] arr` (GC Gen0) | `fixed` block exits at `L52`; C++ stored `p` in `ctx->w`! | Next tick | **BLOCKER (`GC Move UAF`)** |
| `std::span<const double> x` | `L60` | `ScratchArena` epoch `E0` | `arena.reset()` at `L75` rewinds bump pointer | `L71` | **SAFE (`L71 < L75`)** |

---

## 2. Five Domain-Specific Line-by-Line Audit Passes

### Pass A — Non-Owning Views, `std::mdspan`, `Eigen` & Arena Epochs
1. **`std::span`, `std::mdspan`, `submdspan` & `std::string_view` Lifetime:**
   - Reject returning any view bound to a local container/buffer, binding a view member to a constructor rvalue parameter (`Widget(std::string_view s)` called with `std::string{"tmp"}`), or chaining `auto sv = make_string().substr(...)` where `make_string()` is a temporary destroyed at the semicolon!
   - **Extent-Product & Bounds Verification (`std::mdspan`):** Verify `rows * cols` (using overflow-checked `size_t` math) is `<= backing_storage.size()` *before* constructing `std::mdspan(ptr, rows, cols)`. An unchecked dimension mismatch causes silent out-of-bounds matrix reads/writes that even `span` construction won't catch!
2. **`Eigen` Lazy Expression-Template Trap:**
   - Flag **every** `auto M = A * B;`, `auto v = mat.row(i).normalized();`, or `const auto& expr = A + B;`! `Eigen` operators return lightweight expression proxies referencing temporary sub-expressions whose storage dies at `;`. Require explicit concrete types (`Eigen::MatrixXd M = A * B;`) or `.eval()`.
3. **`ScratchArena` / `pmr::monotonic_buffer_resource` Epoch Resets:**
   - Trace every `arena.reset()` / `pool.release()` call and prove **zero** `span`, `mdspan`, `pmr::vector`, or raw pointers allocated prior to the reset are dereferenced afterward. Pass `ScratchArena` **by value** into leaf scopes when temporary bump allocations must unwind automatically without touching caller state.
4. **C-String Null-Termination Trap:**
   - Reject `sv.data()` or `span.data()` passed to `fopen`, `std::filesystem::path` (when expecting `\0`), `strlen`, `atoi`, or `printf("%s")`—`string_view::remove_suffix` and sub-slices are **not** null-terminated!

### Pass B — RAII, Rule of Zero/Five & Exception-Safe Allocation
1. **Zero Raw Owning Pointers:** Flag every bare `new`, `new[]`, `delete`, `delete[]`, `malloc`, `calloc`, `realloc`, or `free` outside dedicated low-level allocator/interop wrappers (`R.11`, `cppcoreguidelines-owning-memory`).
2. **Rule of Zero vs. Rule of Five (`C.20`, `C.21`):**
   - Any class defining a custom destructor (`~T()`), copy ctor, or move ctor **must** explicitly define, `= default`, or `= delete` all 5 special members.
   - Move constructors and move-assignment operators **must** be `noexcept` and reset the moved-from source handle (`std::exchange(other.ptr_, nullptr)`) to prevent double-`free`!
3. **Multi-Resource Constructor Leak Hazard:**
   - If a constructor acquires two raw handles (`h1 = open_a(); h2 = open_b();`) and `open_b()` throws, `~T()` **does not run**—leaking `h1`! Wrap each sub-resource in its own RAII member (`std::unique_ptr<T, Deleter>`) immediately upon acquisition.
4. **Custom Deleter Mismatch:** Ensure `new T[n]` is never paired with scalar `delete` (`std::unique_ptr<T[]>` required), and C API handles (`FILE*`, `sqlite3*`, `HiGHS*`) use stateless struct deleters (`unique_ptr<FILE, FileCloser>`).

### Pass C — Container Reallocation & Iterator Invalidation
1. **`std::vector` / `std::string` Growth Across Live References:**
   - Audit every loop or call sequence holding `T*`, `T&`, `vector::iterator`, or `std::span<T>` while calling `push_back`, `emplace_back`, `insert`, `resize`, or `reserve` on the same container—even a single reallocation invalidates **all** prior pointers/spans (`UAF`)! Store integer indices (`size_t idx`) or `reserve(exact_bound)` upfront and `assert(v.size() < v.capacity())`.
2. **Associative Container Rehash & Erase-While-Iterating:**
   - `std::unordered_map` / `unordered_set` `insert` / `operator[]` can rehash and invalidate **iterators** (pointers/references to node values survive in `unordered_map`, **not** in C++23 `std::flat_map`!).
   - Never write `for (auto it = c.begin(); it != c.end(); ++it) if (pred(*it)) c.erase(it);`—use `std::erase_if(c, pred)` or `it = c.erase(it)`.

### Pass D — Lambda Captures, Async Tasks & Coroutine Frame Lifetimes
1. **Escaping `[&]` or `[this]` Lambdas (`F.53`, `EXP61-CPP`):**
   - Flag **every** default `[&]` or `[this]` capture in a lambda returned from a function, stored in `std::function` / `std::move_only_function`, posted to an `asio::io_context` / thread pool, or registered as an event callback. Require explicit value/move captures (`[cfg = std::move(cfg), self = shared_from_this()]`).
2. **C++20/23 Coroutine Suspension Traps (`CP.51–CP.53`):**
   - **Capturing coroutine lambdas:** Never invoke a stateful/capturing lambda returning `awaitable<T>` unless the lambda closure object itself outlives `co_await` completion—the closure is **not** copied into the coroutine frame!
   - **Reference/View coroutine parameters:** Flag coroutine functions (`task<T> foo(std::string_view s, const Matrix& m)`) that suspend (`co_await`); caller temporaries bound to `s` or `m` die at the first suspension point! Take owning values (`std::string`, `Matrix`) by value.

### Pass E — `.NET` (`[LibraryImport]` & `C++/CLI` `/clr`) Interop Boundaries
When a slice includes `.cs`, `.cpp` `extern "C"` exports, or `/clr` files (see **`cpp-dotnet-interop-and-cli`**):
1. **Handle Ownership:** Flag raw `IntPtr`/`nint` fields wrapped with a manual C# finalizer `~Wrapper()`—require `SafeHandleZeroOrMinusOneIsInvalid` to prevent concurrent JIT finalization *during* an active P/Invoke call.
2. **GC Pinning & 64-Byte SIMD Alignment:**
   - Reject C++ saving any pointer obtained from C# `fixed`, `ReadOnlySpan<T>`, or C++/CLI `cli::pin_ptr<T>` beyond the synchronous call frame.
   - Reject passing managed `T[]` arrays into C++ kernels using `alignas(64)` / `std::assume_aligned<64>` / `Eigen::Aligned64`—require `NativeMemory.AlignedAlloc(bytes, 64)` or C++-allocated SoA storage.
3. **Cross-Heap Free, Callbacks & Dual `/clr` Cleanup:**
   - Verify every C++ allocation has a paired `extern "C"` C++ destroy function (never `Marshal.FreeHGlobal`), `[UnmanagedCallersOnly]` callbacks catch all managed exceptions, `extern "C"` exports are `noexcept`, and every C++/CLI `ref class` owning native memory implements **both** `~T()` (`Dispose`) and `!T()` (`Finalize`) using `__nullptr` for native pointers and `msclr::auto_gcroot<U^>` for managed callbacks.
