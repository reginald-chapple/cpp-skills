# Complete C++20/23 Code Review Checklist & `.clang-tidy` Baseline

*Synthesized from the ISO C++ Core Guidelines, CMU SEI CERT C++, OpenSSF Compiler Hardening Guide (2026), and LLVM `clang-tidy` diagnostics.*

## 1. Lifetime, Views, Lambdas & Coroutines (`Blocker`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| Dangling view return | `std::string_view f() { std::string s = g(); return s; }` | Return owning `std::string` (or `std::vector<T>` instead of `std::span<T>`) |
| View bound to temporary | `std::string_view sv = get_name() + "_v2";` | Store `const std::string s = ...;` or bind only inside a single full-expression |
| Range-`for` temporary lifetime trap | `for (auto& x : make_wrapper().items())` *(pre-C++23 UB!)* | Hoist temporary (`auto w = make_wrapper(); for (auto& x : w.items())`) unless targeting pure C++23 (`P2718`) |
| Non-null-terminated `string_view` to C | `std::fopen(sv.data(), "rb")` or `std::strlen(sv.data())` | Accept `const char*` (`czstring`) or `std::filesystem::path` when calling C APIs |
| Escaping `[&]` lambda (`EXP61-CPP`) | `pool.post([&] { process(local_req); });` | Capture by value/move: `pool.post([req = std::move(local_req)] { ... });` |
| Coroutine reference parameter UAF | `Task<void> run(std::string_view url, const Cfg& c)` | Pass coroutine arguments **by value** (`std::string url, Cfg c`) so they live in the coroutine frame |
| Lambda coroutine `this` UAF | `auto coro = [this]() -> Task<void> { co_await io(); use(m_); };` | Avoid stateful lambda coroutines or capture `self = shared_from_this()` *and* copy into a parameter |
| Container reallocation invalidation | `auto& first = v[0]; v.push_back(x); use(first);` | Index by `std::size_t` across mutations, or `v.reserve(cap)` upfront and assert capacity |
| Associative erase loop invalidation | `for (auto it = m.begin(); it != m.end(); ++it) if (p(*it)) m.erase(it);` | `std::erase_if(m, pred);` (C++20) or `it = m.erase(it);` |

## 2. Polymorphism, Special Members, Exceptions & Type-Punning UB (`Blocker` / `High`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| Deleting derived via non-virtual base | `struct Base { virtual void f(); ~Base(); };` | `virtual ~Base() = default;` (or `protected ~Base() = default;` if never owned via `Base*`) |
| Object slicing (`OOP51-CPP` / `C.67`) | `void handle(Base b);` or copyable polymorphic `Base` | `= delete` copy/move ctors & assignment on polymorphic `Base`; pass `const Base&` or `unique_ptr<Base>` |
| Virtual call in ctor/dtor (`OOP50-CPP`) | `Base::Base() { init_virtual(); }` | Call `private` non-virtual helpers or pass configuration into `Base` constructor |
| Throwing destructor (`ERR50-CPP`) | `~Conn() { send_bye(); }` *(throws -> `std::terminate`!)* | Mark destructors `noexcept` (implicit); swallow/log errors on teardown and offer explicit `close()` |
| Non-`noexcept` move operations | `Buf(Buf&& other)` *(missing `noexcept`)* | Mark move ctor, move `operator=`, and `swap` `noexcept` so `std::vector::resize` moves instead of copying |
| Rule of Zero / Five violation | Defining `~Foo()` while leaving implicit copy ctor active | Prefer **Rule of Zero** (RAII members); if writing custom dtor, explicitly `= delete` or define all 5 special members |
| Type-punning UB (`Pro.type`) | `*(uint32_t*)&flt` or reading inactive `union` member | `std::bit_cast<std::uint32_t>(flt)` (C++20), `std::memcpy`, or `std::variant<A, B>` |
| Unaligned buffer dereference | `auto* hdr = reinterpret_cast<const Hdr*>(buf + 1);` | `Hdr hdr; std::memcpy(&hdr, buf + 1, sizeof(Hdr));` + explicit endian conversion (`std::byteswap` C++23) |
| Signed overflow / narrowing | `int sz = a * b;` or `if (x + n < x)` | Pre-check `count > SIZE_MAX / sizeof(T)` or `__builtin_mul_overflow`; use `gsl::narrow<T>(v)` |

## 3. Concurrency, Atomics & Async Safety (`Blocker` / `High`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| Holding mutex across `co_await` | `std::lock_guard lk{mtx_}; co_await sock.send(buf);` | Copy data under lock in an inner `{ std::lock_guard lk{mtx_}; ... }` block *before* `co_await`! |
| `volatile` used for thread sync | `volatile bool stop = false;` shared across threads | `std::atomic<bool>` or C++20 `std::jthread` + `std::stop_token` |
| Unchecked condvar wait | `cv.wait(lk); process(queue.front());` | Always pass predicate: `cv.wait(lk, [&] { return !queue.empty() \|\| st.stop_requested(); });` |
| Multi-mutex lock inversion | Locking `mtx_a` then `mtx_b` in one path, `b` then `a` elsewhere | Acquire both atomically via `std::scoped_lock lk{mtx_a, mtx_b};` |
| Detaching `std::thread` on shutdown | `std::thread{worker}.detach();` accessing module globals | Use RAII `std::jthread` (joins automatically and signals `std::stop_token` on destruction) |

## 4. Security, C Interop & Supply Chain (`Blocker` / `High`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| Dead-store secret wipe (`MSC06-C`) | `std::memset(key, 0, sizeof(key));` in destructor | Use `memset_s`, `explicit_bzero`, `SecureZeroMemory`, or `volatile` byte wipe + `asm volatile("" ::: "memory")` |
| Timing side-channel on MAC/token | `mac_a == mac_b` or `std::memcmp(a, b, 32) == 0` | Constant-time XOR-accumulate `ct_equal(span_a, span_b)` |
| Weak PRNG for crypto (`MSC50-CPP`) | `std::mt19937` or `std::rand()` for keys/nonces/tokens | OS CSPRNG (`arc4random_buf`, `getrandom`, `BCryptGenRandom`) |
| Exceptions crossing `extern "C"` | C callback invokes throwing C++ function without `try` | Mark `extern "C"` entry points `noexcept` and wrap body in `try { ... } catch (...) { return ERR; }` |
| `<cctype>` signed `char` UB | `std::isspace(ch)` where `ch` is `char` | `std::isspace(static_cast<unsigned char>(ch))` |
| Floating supply-chain refs | `FetchContent_Declare(... GIT_TAG main)` | Pin release `URL` + `URL_HASH SHA256=...` (or 40-hex commit SHA) and lock `vcpkg.json` / `conan.lock` |

## 5. API Contracts, Ownership, Value Categories, ODR & CMake (`Medium`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| Raw owning pointers | `Widget* make_widget();` or `new`/`delete` in app logic | `std::unique_ptr<Widget>` (`std::shared_ptr` only for true shared lifetime) |
| Read-only string/buffer allocation | `void log(const std::string& s, const std::vector<int>& v)` | `void log(std::string_view s, std::span<const int> v)` |
| Pessimizing `return std::move` | `std::string f() { std::string s; return std::move(s); }` | `return s;` (enables guaranteed copy elision / NRVO!) |
| Moving from `const` object | `const std::string s = ...; sink(std::move(s));` | Remove `const` on source local if moving out (`std::move` on `const T` silently calls copy ctor!) |
| Greedy forwarding constructor | `template <class T> Foo(T&& x);` *(beats `Foo(const Foo&)`)!* | Constrain: `template <class T> requires (!std::same_as<std::remove_cvref_t<T>, Foo>) explicit Foo(T&& x);` |
| Missing `explicit` / `[[nodiscard]]` / `override` | `Buffer(size_t n);` / `Error parse();` / `virtual void run();` | Mark 1-arg ctors `explicit`, pure/status functions `[[nodiscard]]`, and overrides `override` |
| Header ODR & namespace pollution | `using namespace std;` or `int g = 0;` in `.hpp` | Qualify `std::` in headers; use `inline constexpr` for header constants and `inline` for header functions |
| Reserved header guards (`NL.8`) | `#ifndef _MY_HEADER_HPP_` or `int __tmp;` | `#ifndef MYPKG_MY_HEADER_HPP` (zero `__` and zero `_Capital` identifiers) |
| Legacy non-target CMake | `include_directories(...)`, `link_libraries(...)`, `file(GLOB SRCS *.cpp)` | Explicit source lists + `target_include_directories` / `target_link_libraries` / `target_compile_features(... cxx_std_23)` |

## 6. Modern Idioms, Containers, Ranges & Performance Polish (`Low`)

| Check | Anti-Pattern | Preferred C++20/23 Fix |
| :--- | :--- | :--- |
| C-style / functional casts | `(int)x` or `double(n)` | `static_cast<int>(x)` or `gsl::narrow<int>(x)` |
| Repeated `map` string key allocation | `std::map<std::string, V> m; m.find("key");` *(allocates `string`!)* | Transparent comparator `std::map<std::string, V, std::less<>>` (and transparent `Hash` + `std::equal_to<>` on `unordered_map`) |
| Double lookup on insert/update | `if (!m.count(k)) m[k] = make_v();` | `m.try_emplace(k, args...)` or `if (auto it = m.find(k); it != m.end())` |
| Unreserved vector growth loop | `for (auto& x : src) out.push_back(f(x));` | `out.reserve(src.size());` (or C++23 `std::ranges::to<std::vector>(src \| std::views::transform(f))`) |
| Raw index search/filter loops | Manual `found = true; break;` `for` loops | `std::ranges::any_of`, `std::ranges::find_if`, `std::erase_if` |

---

## 7. Production `.clang-tidy` Baseline Configuration

Drop `.clang-tidy` at the repository root and run `clang-tidy -p build` against `compile_commands.json` (`cmake -DCMAKE_EXPORT_COMPILE_COMMANDS=ON`):

```yaml
Checks: >
  -*,
  bugprone-*,
  -bugprone-easily-swappable-parameters,
  cert-*,
  concurrency-*,
  cppcoreguidelines-*,
  -cppcoreguidelines-avoid-magic-numbers,
  -cppcoreguidelines-pro-bounds-pointer-arithmetic,
  misc-confusable-identifiers,
  misc-misleading-bidirectional,
  misc-misleading-identifier,
  misc-unused-parameters,
  modernize-*,
  -modernize-use-trailing-return-type,
  performance-*
WarningsAsErrors: >
  bugprone-dangling-handle,
  bugprone-string-constructor,
  bugprone-use-after-move,
  cert-dcl50-cpp,
  cert-err50-cpp,
  cert-oop50-cpp,
  cppcoreguidelines-slicing,
  misc-misleading-bidirectional,
  modernize-use-override,
  performance-move-const-arg,
  performance-noexcept-move-constructor
HeaderFilterRegex: '^(include|src)/.*'
FormatStyle: file
```

---

## 8. Structured Review Comment Template

```markdown
### Blocker
- **`include/net/session.hpp:84` — Dangling `std::string_view` across `co_await` (`EXP54-CPP`)**
  - **Issue:** `Session::fetch(std::string_view path)` suspends at `co_await socket_.connect()`; callers passing a temporary `std::string` destroy the backing buffer before resumption.
  - **Fix:** Take `std::string path` by value in the coroutine signature so the coroutine frame owns the storage.

### High
- **`src/cache/lru.hpp:42` — Move constructor missing `noexcept`**
  - **Issue:** `Entry(Entry&&)` is not marked `noexcept`, forcing `std::vector<Entry>::reserve()` to fall back to O(N) deep copies.
  - **Fix:** Mark `Entry(Entry&&) noexcept = default;` and `Entry& operator=(Entry&&) noexcept = default;`.
```
