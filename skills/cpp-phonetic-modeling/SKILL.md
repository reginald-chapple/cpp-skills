---
name: cpp-phonetic-modeling
description: >-
  Guides clean-room, OS-agnostic C++20/23 classical phonetic modeling and
  lexicon compilation for ASR: 39-phone stress-stripped ARPAbet + SIL/filler
  inventories, CMUdict parsing with numbered pronunciation variants (WORD(2)),
  flat CSR/arena-packed integer-interned lexicons with transparent string_view
  lookup, context-dependent cross-word triphone construction (L-C+R with
  b/i/e/s word-position tags), compressed dict2pid senone-sequence mapping
  (xwdssid/cimap) and mdef backoff cascades, deterministic rule/LTS OOV
  grapheme-to-phoneme (G2P) + digit/acronym expansion, and fail-fast
  std::expected integrity validation. Use when building ASR lexicons,
  triphone mappers, or deterministic G2P in C++.
---

# C++20/23 Phonetic Modeling, Lexicons, Triphones & OOV G2P

Clean-room, OS-agnostic ISO C++23 phonetic modeling synthesized from **PocketSphinx (`dict.c`, `dict2pid.c`, `bin_mdef.c`, `mdef.h`, `cmudict-en-us.dict`, BSD-2-Clause)**, **HTK Book (Ch. 10 & 12 mathematical specification; note HTK source is academic-restricted)**, and **Julius (`gramtools/yomi2voca`, BSD-3-Clause)**, empirically verified with LLVM Clang 23 (`-Wfunction-effects` `[[clang::nonblocking]]`, `-flifetime-safety`, `-Wunsafe-buffer-usage`, `clang-tidy`, `ASan` + `UBSan` + leak check).

> **Scope Distinction:** Use **`cpp-phonetic-modeling`** for phoneme symbol sets, pronunciation dictionaries, multi-pronunciation variants, context-dependent triphone construction (`dict2pid`), and deterministic OOV G2P. Feed compiled lexicons and senone-sequence IDs downstream into **`cpp-classical-speech-recognition`** (HMM/GMM scoring), **`cpp-grammar-constrained-recognition`** (JSGF/FSG lexical trees), and **`cpp-speech-decoding`** (Viterbi search); pair with **`cpp-containers-iterators-and-ranges`** (transparent `string_view` lookup), **`cpp-error-handling-and-contracts`** (`std::expected`), and **`cpp-performance-and-low-level-memory`** (CSR/arena layout).

## Five Mandatory Phonetic Modeling Rules

1. **Normalize Orthography & Strip Vowel Stress Digits Consistently:**
   - Match the acoustic model's exact phone inventory (e.g., 39 stress-stripped ARPAbet phones `AA..ZH` + `SIL` + filler phones `+NSN+`/`+SPN+`). Strip trailing CMUdict stress digits (`0`/`1`/`2` on vowels like `AH0 -> AH`), case-fold word tokens consistently, preserve numbered pronunciation variants (`WORD`, `WORD(2)`, `WORD(3)`) linked to one canonical base `WordId`, and isolate special tokens (`<s>`, `</s>`, `<sil>`) in the filler range.
2. **Model Word-Boundary & Cross-Word Triphones Explicitly (`dict2pid` Pattern):**
   - Expand pronunciations into context-dependent triphones `L-C+R` tagged with word position (`b` begin, `i` internal, `e` end, `s` single-phone word). Resolve single-phone words (`lrdiph`), word-initial left contexts (`ldiph`), and compressed word-final right contexts (`rssid` + `cimap`) into tied senone-sequence IDs (`Ssid`) via deterministic `mdef` backoff (exact -> alternate position -> silence-context substitution -> optional biphone -> CI monophone).
3. **Use Flat Integer IDs & Arena/CSR-Packed Lexicon Tables:**
   - Intern every phone (`std::uint16_t PhoneId`), word (`std::uint32_t WordId`), pronunciation (`std::uint32_t PronId`), and senone sequence (`std::uint16_t Ssid`) into contiguous flat vectors/CSR slices (`char` string pool + `PhoneId` phone pool). Never allocate `std::string` or `std::vector<std::string>` inside decoder search loops; use transparent `std::string_view` lookup at vocabulary boundaries.
4. **Provide Deterministic OOV Grapheme-to-Phoneme (G2P) & Number/Acronym Expansion:**
   - Handle unseen proper nouns, acronyms (`SKU`, `HVAC`), and digit/alphanumeric strings via deterministic text normalization, digit/acronym verbalization, and context-sensitive letter-to-sound (NRL/Elovitz-style LTS) rule tables so dynamic vocabularies never fail silently on OOV words.
5. **Validate Lexicon-to-Acoustic-Model Integrity at Load Time (`std::expected`):**
   - Reject any dictionary entry referencing an unknown phoneme, an empty pronunciation, malformed variant syntax (`""`, `"()"`), or a missing `SIL` phone at load time via `std::expected`—never silently drop words or risk runtime OOB reads.

## Build & Verification Commands

```sh
# Multi-layer Clang 23 Sema ([[clang::nonblocking]], -flifetime-safety, -Wunsafe-buffer-usage),
# Clang Static Analyzer, clang-tidy & hardened ASan/UBSan/leak verification
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- lexicon_g2p_test.cpp triphone_dict2pid_test.cpp
```

## References
- [Phoneme Inventories, CSR-Packed Lexicons & Deterministic OOV G2P Rules](./references/phoneme-inventories-lexicons-and-g2p-rules.md) — ARPAbet/IPA/filler inventory contracts, stress-digit & variant normalization, legacy `dict.c` OOB/heap traps, flat CSR arena lexicon with transparent `string_view` lookup, deterministic acronym/digit verbalizer + LTS rule engine, and verified C++23 implementations.
- [Context-Dependent Triphones, `mdef` Backoff Cascades & Compressed `dict2pid` Mapping](./references/context-dependent-triphones-and-dict-to-pid-mapping.md) — Monophone vs. word-internal vs. cross-word triphone trade-offs, word-position (`b`/`i`/`e`/`s`) expansion, PocketSphinx `bin_mdef_phone_id_nearest` backoff flowchart, legacy `dict2pid.c` off-by-one & $N_{\text{ci}}^3$ bloat fixes, compressed `xwdssid`/`cimap` tables, and `[[clang::nonblocking]]`-verified C++23 lookup implementations.
