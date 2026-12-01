# Container Selection, Heterogeneous Lookup & Iterator Invalidation

Distilled from **ISO C++ Core Guidelines (`SL.con.1`–`SL.con.4`)**, **SEI CERT C++ (`CTR50-CPP`–`CTR56-CPP`)**, and **cppreference C++20/C++23**.

## 1. STL Container Selection & Cache-Locality Matrix

| Container | Memory Layout | Lookup / Access | Insert / Erase | Primary C++20/23 Use Case & Gotcha |
| :--- | :--- | :--- | :--- | :--- |
| **`std::vector<T>`** | Contiguous heap array | `O(1)` index | `O(1)` amortized back; `O(N)` middle | **Default container (`SL.con.2`).** Hardware prefetcher friendly; use `reserve(n)` to prevent intermediate reallocations. Avoid `vector<bool>` proxy bitfield traps! |
| **`std::array<T, N>`** | Contiguous inline/stack | `O(1)` index (`constexpr`) | Fixed size `N` | **Replaces C arrays (`SL.con.1`).** Zero heap overhead, never decays silently to `T*`, supports `.size()` and structured bindings. |
| **`std::deque<T>`** | Segmented fixed-size blocks | `O(1)` double-deref | `O(1)` front & back; `O(N)` middle | Sliding windows, work-stealing queues, or stable element addresses across `push_back`/`push_front` (**never** contiguous—cannot convert to `std::span`!). |
| **`std::unordered_map<K, V>`** | Bucket array + heap nodes | `O(1)` avg; `O(N)` worst | `O(1)` avg (`rehash` spikes) | Large dynamic key-value sets. **Always enable transparent `string_view` hash + `std::equal_to<>`** for string keys to avoid per-lookup heap allocations! |
| **`std::flat_map<K, V>`** *(C++23)* | Dual sorted `std::vector`s | `O(log N)` contiguous binary search | `O(N)` shift (or bulk sort once) | Read-dominant symbol/config maps (`<flat_map>`). Dramatically fewer LLC cache misses than `std::map` red-black trees. |
| **`std::map<K, V>`** | Red-black tree heap nodes | `O(log N)` pointer chase | `O(log N)` (`extract`/`merge` `O(log N)`) | Only when **both** sorted traversal **and** persistent iterator/node address stability across arbitrary inserts/erases are mandatory. |

---

## 2. Complete Iterator, Pointer & Reference Invalidation Rules

Holding invalidated iterators, pointers, or references across container mutation is **Undefined Behavior (`CERT CTR51-CPP`)** and one of the top sources of C++ Use-After-Free bugs:

| Container | Insertion Effect on Iterators | Insertion Effect on Pointers / `&elem` | Erasure Effect on Iterators & References |
| :--- | :--- | :--- | :--- |
| **`std::vector` / `std::string`** | If `size == capacity` (reallocation): **ALL** iterators invalidated. Otherwise: at & after insertion point (`end()` always invalidated). | If reallocated: **ALL pointers, `&v[i]`, and `std::span` views dangle (UAF)!** Otherwise: at & after insertion point. | Erased element + **all subsequent** elements (`end()` always invalidated). |
| **`std::deque`** | **ALL iterators invalidated** on *any* insert (even `push_back`/`push_front`!). | `push_front`/`push_back`: **All existing pointers/references remain VALID!** Middle insert: **ALL** invalidated. | At front/back: only erased element (& `end()`). In middle: **ALL** iterators, pointers, and references invalidated! |
| **`std::unordered_map` / `set`** | If `rehash` triggered (`size + n > max_load_factor() * bucket_count()`): **ALL iterators invalidated**. Otherwise: none. | **All existing node pointers & references remain VALID** even across `rehash`! | **Only** the erased element's iterators, pointers, and references are invalidated. |
| **`std::flat_map` / `flat_set`** | **ALL** iterators, pointers, and references invalidated (delegates to underlying sorted `vector`s). | **ALL** invalidated on insert. | Erased element + all subsequent elements invalidated. |
| **`std::map` / `set` / `list`** | **None** invalidated (including across C++17 node `.extract()` / `.insert(node)`!). | **None** invalidated. | **Only** the erased element is invalidated. |

---

## 3. Heterogeneous `string_view` Lookup, Index Handles & `std::erase_if`

### Anti-Pattern vs. Idiomatic Fix: Eliminating Hidden Allocations & Reallocation UAF

```cpp
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>
#if __has_include(<flat_map>)
#  include <flat_map>
#endif

// 1. C++20 Heterogeneous Lookup for std::unordered_map (zero-alloc string_view lookup)
// BAD: std::unordered_map<std::string, uint32_t> m; m.find(sv);
//      -> Pre-C++20 / default std::hash<std::string> rejects string_view or allocates a
//         temporary heap std::string on every const char* lookup!
struct StringHash {
    using is_transparent = void; // Opts into C++20 heterogeneous find/contains/count/equal_range

    [[nodiscard]] std::size_t operator()(std::string_view sv) const noexcept {
        return std::hash<std::string_view>{}(sv);
    }
    [[nodiscard]] std::size_t operator()(const std::string& s) const noexcept {
        return std::hash<std::string_view>{}(s);
    }
    [[nodiscard]] std::size_t operator()(const char* s) const noexcept {
        return std::hash<std::string_view>{}(s);
    }
};

using SymbolTable = std::unordered_map<
    std::string,
    std::uint32_t,
    StringHash,
    std::equal_to<> // CRITICAL: std::equal_to<void> ALSO provides is_transparent!
>;

// 2. Reallocation UAF vs. Stable Integer Index Handles
struct Order {
    std::uint64_t id{};
    double price{};
};

std::size_t append_with_stable_handle(std::vector<Order>& book, Order next) {
    // ANTI-PATTERN (UAF):
    //   const Order& best = book[0];
    //   book.push_back(next);        // Reallocates buffer when size() == capacity()!
    //   return best.id;              // UNDEFINED BEHAVIOR: reads freed heap memory!

    // FIX: Track stable integer indices across vector growth (or reserve() exact max up front).
    const std::size_t best_idx = 0;
    book.push_back(next);
    return book[best_idx].id == next.id ? 0 : best_idx;
}

// 3. C++20 std::erase / std::erase_if (replaces error-prone erase-remove idiom)
// ANTI-PATTERN:
//   std::remove_if(book.begin(), book.end(), pred); // BUG: container size unchanged; tail holds moved-from junk!
void prune_orders(std::vector<Order>& book, SymbolTable& sym) {
    // O(N) in-place compaction + resize on sequence containers:
    std::erase_if(book, [](const Order& o) { return o.price <= 0.0; });

    // O(N) safe single-pass erasure on associative/unordered containers
    // (avoids manual `it = sym.erase(it)` vs `++it` loop bugs!):
    std::erase_if(sym, [](const auto& kv) { return kv.second == 0u; });
}

void verify_containers() {
    SymbolTable sym;
    sym.try_emplace("AAPL", 100u); // Prefer try_emplace over operator[] or insert(make_pair(...))
    sym.try_emplace("GOOG", 0u);

    // Zero heap allocations: slices string_view and probes bucket directly!
    std::string_view raw_msg = "AAPL:BUY:50";
    auto it = sym.find(raw_msg.substr(0, 4));
    assert(it != sym.end() && it->second == 100u);
    assert(sym.contains("AAPL"));
    // TRAP: sym["AAPL"] STILL constructs a temporary key if missing and mutates non-const maps;
    //       always use .find(sv) for read queries and .try_emplace(std::string(sv), v) for writes!

    std::vector<Order> book{{1, 99.5}, {2, -1.0}};
    (void)append_with_stable_handle(book, Order{3, 101.0});
    prune_orders(book, sym);
    assert(book.size() == 2 && !sym.contains("GOOG"));

#if defined(__cpp_lib_flat_map) && __cpp_lib_flat_map >= 202207L
    // 4. C++23 std::flat_map: bulk-constructs & sorts two contiguous vectors in O(N log N)
    std::vector<std::string> keys{"beta", "alpha"};
    std::vector<int> vals{2, 1};
    std::flat_map<std::string, int, std::less<>> fmap(std::move(keys), std::move(vals));
    assert(fmap.find(std::string_view{"alpha"})->second == 1);
#endif
}
```

---

## 4. Associative Insertion & Mutation Checklist

- **Prefer `try_emplace(key, args...)` over `emplace` or `map[key] = val`:**
  - `map[key] = val` requires `V` to be default-constructible, default-constructs a dummy `V` first, and then overwrites it.
  - `map.emplace(key, arg)` may construct the heap node/value *even when a duplicate key already exists* (and moves from `args`!), whereas `try_emplace` leaves arguments untouched if `key` is already present.
- **Prefer `insert_or_assign(key, val)` for upserts:** Works on non-default-constructible `V` and returns `pair<iterator, bool>` indicating whether insertion (`true`) or assignment (`false`) occurred.
- **Mutate map keys via C++17 `.extract(key)`:** Keys in `std::map`/`std::unordered_map` are `const K`. Instead of erasing and reallocating a new heap node, call `auto nh = m.extract(old_k); if (nh) { nh.key() = new_k; m.insert(std::move(nh)); }` for zero-allocation key renaming.
