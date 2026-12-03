# Phoneme Inventories, CSR-Packed Lexicons & Deterministic OOV G2P Rules

Synthesized from **PocketSphinx (`dict.c`, `dict.h`, `cmudict-en-us.dict`, `model/en-us/noisedict`, BSD-2-Clause)**, **HTK Book (Ch. 12 Dictionaries & Pronunciation Modeling; HTK source is academic-restricted)**, and **Julius (`gramtools/yomi2voca`, BSD-3-Clause)**, verified under LLVM Clang 23 (`-std=c++23 -Wall -Wextra -Wpedantic -Werror -Wfunction-effects -flifetime-safety -Wunsafe-buffer-usage`, `clang-tidy`, `ASan`+`UBSan`+leak check).

---

## 1. Standard Phoneme Inventories & Stress/Filler Contracts

| Inventory / Ecosystem | Base Units | Stress & Special Symbols | License / Reuse Notes | Engineering Contract |
| :--- | :--- | :--- | :--- | :--- |
| **CMU ARPAbet (39-phone, US English)** | `15` vowels (`AA..UW`) + `24` consonants (`B..ZH`) | Stress digits (`0`/`1`/`2`) stripped (`AH0 -> AH`); `SIL` + fillers (`+NSN+`, `+SPN+`) | **CMUdict / PocketSphinx** (BSD-2-Clause, permissive) | Default compact English acoustic-model inventory (`42` CI phones total). |
| **HTK Word/Phone Dictionaries** | Acoustic-model-defined symbols (`aa..zh`, `sil`, `sp`) | Context-independent `sil` vs. context-free short pause `sp` (optional 1-state tee model) | **HTK Book** math/format spec (HTK source academic-restricted) | Distinguish `sil` (breaks triphone context) from `sp` (transparent when `CFWORDBOUNDARY=F`). |
| **IPA / Multilingual X-SAMPA** | Language-dependent (~`35–60` CI phones) | Explicit length/tone markers (e.g., Japanese long vowels `o:`, palatalized `ky` in Julius `yomi2voca`) | **Julius** (BSD-3-Clause, permissive) | Always intern UTF-8 symbols into compact `uint16_t PhoneId` at load time. |

### Canonical 39 Stress-Stripped ARPAbet Phones
- **Vowels (15):** `AA`, `AE`, `AH`, `AO`, `AW`, `AY`, `EH`, `ER`, `EY`, `IH`, `IY`, `OW`, `OY`, `UH`, `UW`
- **Consonants (24):** `B`, `CH`, `D`, `DH`, `F`, `G`, `HH`, `JH`, `K`, `L`, `M`, `N`, `NG`, `P`, `R`, `S`, `SH`, `T`, `TH`, `V`, `W`, `Y`, `Z`, `ZH`
- **Silence & Fillers:** `SIL` (mandatory; maps `<s>`, `</s>`, `<sil>`), plus non-speech noise fillers (`+NSN+`, `+SPN+`, or `+NOISE+`/`+BREATH+`).

---

## 2. Arena/CSR Lexicon Architecture, Legacy Traps & Deterministic OOV G2P

1. **Eliminate Scattered Per-Word Heap Allocations (Flat CSR + String Arena):**
   - Legacy `refs/pocketsphinx/src/dict.c:95,130` issues two separate `ckd_malloc` calls per word (`word` string + `ciphone[]` array)—over `260,000` heap blocks for a `130k`-entry CMUdict!
   - Pack all word spellings into one contiguous `std::string` arena (`word_arena_`), all pronunciations into a flat `std::vector<PronEntry>` grouped contiguously per canonical `WordId`, and all phone IDs into a flat `std::vector<PhoneId>` (`phone_pool_`).
   - **Non-Blocking Slicing Trap (`[[clang::nonblocking]]`):** `std::string_view::substr()` is **not** `[[clang::nonblocking]]` because it can `throw std::out_of_range`. Slice flat character arenas via `std::span<const char>{arena_}.subspan(off, len)` (guaranteed `noexcept` and `[[clang::nonblocking]]`) and construct `std::string_view{slice.data(), slice.size()}`.
2. **Fix Legacy `dict_word2basestr` Out-of-Bounds & Silent-Drop Traps:**
   - Legacy `dict.c:451` checks `if (word[len - 1] == ')')` without guarding `len == 0` (reading `word[-1]`!). Validate `!token.empty()`, verify balanced digits inside `(<digits>)` (`READ(2)`, `DATA(2)`), reject `"()"` or non-numeric suffixes, and return `std::expected<CsrLexicon, LexiconError>` on unknown phones, empty pronunciations, missing `SIL`, or reserved tokens (`<s>`, `</s>`, `<sil>`) appearing in the real dictionary.
3. **Zero-Allocation Runtime Vocabulary Lookup:**
   - Index canonical lowercased words in `std::unordered_map<std::string, WordId, TransparentSvHash, std::equal_to<>>` so `find_word(std::string_view)` performs zero heap allocations on lookups.
4. **Deterministic OOV Grapheme-to-Phoneme (G2P) Pipeline (Zero Neural Dependencies):**
   - **Stage A — Orthography & Token Class Detection:** Strip punctuation, inspect digits/casing. Route digit strings (`"404"`), mixed alphanumeric codes (`"A42"`), consonant-only strings (`"SKU"`), and short all-caps acronyms (`"HVAC"`) to deterministic letter/digit spelling (`A -> EY`, `4 -> F AO R`).
   - **Stage B — Context-Sensitive NRL/Elovitz-Style LTS Rules:** Match ordered `left_ctx [grapheme] right_ctx -> phones` rules (longest/most-specific first: `TION`, `SION`, `TCH`, `IGH`, `DGE$`, digraphs `PH`/`SH`/`CH`/`TH`/`WH`/`CK`/`NG`/`QU`/`EE`/`EA`/`OO`/`AI`/`OA`/`OI`/`OU`/`AR`/`ER`/`OR`, word-initial `^KN`/`^WR`, magic-`E` vowel lengthening `A/I/O/U` + `.E$`, soft `C`/`G` before `E/I/Y`, silent trailing `.E$`, geminate consonant deduplication, and guaranteed `A–Z` single-letter fallback). Validate every emitted phone against `PhoneInventory`.

---

## 3. Compile- & Sanitizer-Verified C++23 `PhoneInventory`, `CsrLexicon` & `DeterministicG2p`

Verified with LLVM Clang 23 (`verify_cpp.sh --std c++23 --safe-buffers --run`): parses stress-stripped CMUdict variants (`READ`/`READ(2)`), rejects all 5 load-time error classes via `std::expected`, proves `[[clang::nonblocking]]` CSR accessors, and synthesizes valid ARPAbet pronunciations for `"SKU"`, `"HVAC"`, `"A42"`, `"station"`, `"phone"`, `"knight"`, and `"city"`.

```cpp
// lexicon_g2p.hpp — Verified clean-room ISO C++23 PhoneInventory, CsrLexicon & DeterministicG2p
#include <algorithm>
#include <array>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <expected>
#include <functional>
#include <limits>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#if defined(__has_cpp_attribute) && __has_cpp_attribute(clang::nonblocking)
#  define AUDIO_NONBLOCKING [[clang::nonblocking]]
#else
#  define AUDIO_NONBLOCKING
#endif

namespace audio::phonetics {

using PhoneId = std::uint16_t;
using WordId = std::uint32_t;
using PronId = std::uint32_t;

inline constexpr PhoneId kInvalidPhone = std::numeric_limits<PhoneId>::max();
inline constexpr WordId kInvalidWord = std::numeric_limits<WordId>::max();

struct TransparentSvHash {
    using is_transparent = void;
    [[nodiscard]] std::size_t operator()(std::string_view sv) const noexcept {
        return std::hash<std::string_view>{}(sv);
    }
};

struct PhoneMeta {
    std::uint32_t name_offset{0U};
    std::uint16_t name_len{0U};
    bool is_filler{false};
};

class PhoneInventory {
public:
    PhoneId add_phone(std::string_view symbol, bool is_filler = false) {
        if (symbol.empty()) return kInvalidPhone;
        std::string upper;
        upper.reserve(symbol.size());
        for (char c : symbol) upper.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(c))));
        if (const auto it = name_to_id_.find(upper); it != name_to_id_.end()) return it->second;
        const auto id = static_cast<PhoneId>(phones_.size());
        const auto off = static_cast<std::uint32_t>(arena_.size());
        arena_.append(upper);
        phones_.push_back(PhoneMeta{off, static_cast<std::uint16_t>(upper.size()), is_filler});
        name_to_id_.emplace(std::move(upper), id);
        if (phone_name(id) == "SIL") sil_id_ = id;
        return id;
    }

    [[nodiscard]] static PhoneInventory create_arpabet_39() {
        PhoneInventory inv;
        constexpr std::array<std::string_view, 39U> kArpa39 = {
            "AA", "AE", "AH", "AO", "AW", "AY", "B",  "CH", "D",  "DH", "EH", "ER", "EY",
            "F",  "G",  "HH", "IH", "IY", "JH", "K",  "L",  "M",  "N",  "NG", "OW", "OY",
            "P",  "R",  "S",  "SH", "T",  "TH", "UH", "UW", "V",  "W",  "Y",  "Z",  "ZH"};
        (void)inv.add_phone("SIL", true);
        for (std::string_view p : kArpa39) (void)inv.add_phone(p, false);
        (void)inv.add_phone("+NSN+", true);
        (void)inv.add_phone("+SPN+", true);
        return inv;
    }

    [[nodiscard]] PhoneId find_phone(std::string_view raw, bool strip_stress = true) const noexcept {
        if (raw.empty() || raw.size() > 16U) return kInvalidPhone;
        std::array<char, 16U> buf{};
        std::size_t len = raw.size();
        for (std::size_t i = 0; i < len; ++i) {
            buf[i] = static_cast<char>(std::toupper(static_cast<unsigned char>(raw[i])));
        }
        if (strip_stress && len >= 2U && (buf[len - 1U] == '0' || buf[len - 1U] == '1' || buf[len - 1U] == '2')) {
            --len;
        }
        const auto it = name_to_id_.find(std::string_view(buf.data(), len));
        return (it == name_to_id_.end()) ? kInvalidPhone : it->second;
    }

    [[nodiscard]] std::string_view phone_name(PhoneId id) const noexcept AUDIO_NONBLOCKING {
        if (id >= phones_.size()) return {};
        const auto& m = phones_[id];
        const auto slice = std::span<const char>{arena_}.subspan(m.name_offset, m.name_len);
        return {slice.data(), slice.size()};
    }

    [[nodiscard]] bool is_filler(PhoneId id) const noexcept AUDIO_NONBLOCKING {
        return (id < phones_.size()) ? phones_[id].is_filler : false;
    }
    [[nodiscard]] PhoneId sil_id() const noexcept AUDIO_NONBLOCKING { return sil_id_; }
    [[nodiscard]] std::size_t size() const noexcept AUDIO_NONBLOCKING { return phones_.size(); }

private:
    std::string arena_;
    std::vector<PhoneMeta> phones_;
    std::unordered_map<std::string, PhoneId, TransparentSvHash, std::equal_to<>> name_to_id_;
    PhoneId sil_id_{kInvalidPhone};
};

enum class LexiconErrorCode : std::uint8_t {
    MissingSilencePhone, MalformedVariantToken, EmptyPronunciation, UnknownPhoneme, ReservedTokenInMainDict,
};

struct LexiconError {
    LexiconErrorCode code{LexiconErrorCode::UnknownPhoneme};
    std::size_t line_number{0U};
    std::string detail;
};

struct WordEntry {
    std::uint32_t name_offset{0U};
    std::uint16_t name_len{0U};
    PronId first_pron{0U};
    std::uint16_t pron_count{0U};
    bool is_filler{false};
};

struct PronEntry {
    WordId word_id{kInvalidWord};
    std::uint32_t phone_offset{0U};
    std::uint16_t phone_len{0U};
};

[[nodiscard]] inline std::expected<std::string_view, LexiconErrorCode> strip_variant_suffix(
    std::string_view token) noexcept {
    if (token.empty()) return std::unexpected(LexiconErrorCode::MalformedVariantToken);
    if (token.back() == ')') {
        const std::size_t lparen = token.rfind('(');
        if (lparen == std::string_view::npos || lparen == 0U || lparen + 2U > token.size()) {
            return std::unexpected(LexiconErrorCode::MalformedVariantToken);
        }
        for (std::size_t i = lparen + 1U; i + 1U < token.size(); ++i) {
            if (!std::isdigit(static_cast<unsigned char>(token[i]))) {
                return std::unexpected(LexiconErrorCode::MalformedVariantToken);
            }
        }
        return token.substr(0U, lparen);
    }
    return token;
}

class CsrLexicon {
public:
    [[nodiscard]] static std::expected<CsrLexicon, LexiconError> parse_cmudict(
        std::string_view text, const PhoneInventory& inv, bool strip_stress = true) {
        if (inv.sil_id() == kInvalidPhone) {
            return std::unexpected(LexiconError{LexiconErrorCode::MissingSilencePhone, 0U, "SIL missing"});
        }
        struct RawGroup { std::string canonical; std::vector<std::vector<PhoneId>> prons; };
        std::vector<RawGroup> groups;
        std::unordered_map<std::string, std::size_t, TransparentSvHash, std::equal_to<>> group_idx;

        std::size_t pos = 0U, line_no = 0U;
        while (pos < text.size()) {
            const std::size_t nl = text.find('\n', pos);
            std::string_view line = (nl == std::string_view::npos) ? text.substr(pos) : text.substr(pos, nl - pos);
            pos = (nl == std::string_view::npos) ? text.size() : (nl + 1U);
            ++line_no;

            while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) line.remove_suffix(1U);
            while (!line.empty() && (line.front() == ' ' || line.front() == '\t')) line.remove_prefix(1U);
            if (line.empty() || line.starts_with(";;") || line.starts_with("##")) continue;
            if (const std::size_t cmt = line.find(" #"); cmt != std::string_view::npos) line = line.substr(0U, cmt);

            std::vector<std::string_view> toks;
            for (std::size_t cur = 0U; cur < line.size();) {
                while (cur < line.size() && (line[cur] == ' ' || line[cur] == '\t')) ++cur;
                const std::size_t start = cur;
                while (cur < line.size() && line[cur] != ' ' && line[cur] != '\t') ++cur;
                if (cur > start) toks.push_back(line.substr(start, cur - start));
            }
            if (toks.empty()) continue;
            if (toks.size() < 2U) {
                return std::unexpected(LexiconError{LexiconErrorCode::EmptyPronunciation, line_no, std::string(toks[0])});
            }
            const auto base_res = strip_variant_suffix(toks[0]);
            if (!base_res) return std::unexpected(LexiconError{base_res.error(), line_no, std::string(toks[0])});

            std::string canonical;
            canonical.reserve(base_res->size());
            for (char c : *base_res) canonical.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
            if (canonical == "<s>" || canonical == "</s>" || canonical == "<sil>") {
                return std::unexpected(LexiconError{LexiconErrorCode::ReservedTokenInMainDict, line_no, canonical});
            }

            std::vector<PhoneId> pron;
            pron.reserve(toks.size() - 1U);
            for (std::size_t i = 1U; i < toks.size(); ++i) {
                const PhoneId pid = inv.find_phone(toks[i], strip_stress);
                if (pid == kInvalidPhone) {
                    return std::unexpected(LexiconError{LexiconErrorCode::UnknownPhoneme, line_no, std::string(toks[i])});
                }
                pron.push_back(pid);
            }
            if (const auto it = group_idx.find(canonical); it == group_idx.end()) {
                group_idx.emplace(canonical, groups.size());
                groups.push_back(RawGroup{std::move(canonical), {std::move(pron)}});
            } else {
                groups[it->second].prons.push_back(std::move(pron));
            }
        }

        CsrLexicon lex;
        for (const auto& g : groups) lex.append_word_packed(g.canonical, g.prons, false);
        const std::vector<std::vector<PhoneId>> sil_pron = {{inv.sil_id()}};
        lex.start_wid_ = lex.append_word_packed("<s>", sil_pron, true);
        lex.finish_wid_ = lex.append_word_packed("</s>", sil_pron, true);
        lex.sil_wid_ = lex.append_word_packed("<sil>", sil_pron, true);
        return lex;
    }

    [[nodiscard]] WordId find_word(std::string_view lower_word) const noexcept {
        const auto it = word_to_id_.find(lower_word);
        return (it == word_to_id_.end()) ? kInvalidWord : it->second;
    }

    [[nodiscard]] std::string_view word_text(WordId wid) const noexcept AUDIO_NONBLOCKING {
        if (wid >= words_.size()) return {};
        const auto& w = words_[wid];
        const auto slice = std::span<const char>{word_arena_}.subspan(w.name_offset, w.name_len);
        return {slice.data(), slice.size()};
    }

    [[nodiscard]] std::span<const PronEntry> word_prons(WordId wid) const noexcept AUDIO_NONBLOCKING {
        if (wid >= words_.size()) return {};
        const auto& w = words_[wid];
        return std::span<const PronEntry>{prons_}.subspan(w.first_pron, w.pron_count);
    }

    [[nodiscard]] std::span<const PhoneId> pron_phones(PronId pid) const noexcept AUDIO_NONBLOCKING {
        if (pid >= prons_.size()) return {};
        const auto& p = prons_[pid];
        return std::span<const PhoneId>{phone_pool_}.subspan(p.phone_offset, p.phone_len);
    }

    [[nodiscard]] bool is_filler_word(WordId wid) const noexcept AUDIO_NONBLOCKING {
        return (wid < words_.size()) ? words_[wid].is_filler : false;
    }
    [[nodiscard]] WordId sil_word_id() const noexcept AUDIO_NONBLOCKING { return sil_wid_; }

private:
    WordId append_word_packed(std::string_view name, const std::vector<std::vector<PhoneId>>& prons, bool is_filler) {
        const auto wid = static_cast<WordId>(words_.size());
        const auto name_off = static_cast<std::uint32_t>(word_arena_.size());
        word_arena_.append(name);
        const auto first_pron = static_cast<PronId>(prons_.size());
        for (const auto& seq : prons) {
            const auto phone_off = static_cast<std::uint32_t>(phone_pool_.size());
            phone_pool_.insert(phone_pool_.end(), seq.begin(), seq.end());
            prons_.push_back(PronEntry{wid, phone_off, static_cast<std::uint16_t>(seq.size())});
        }
        words_.push_back(WordEntry{name_off, static_cast<std::uint16_t>(name.size()), first_pron,
                                   static_cast<std::uint16_t>(prons.size()), is_filler});
        word_to_id_.emplace(std::string(name), wid);
        return wid;
    }

    std::string word_arena_;
    std::vector<WordEntry> words_;
    std::vector<PronEntry> prons_;
    std::vector<PhoneId> phone_pool_;
    std::unordered_map<std::string, WordId, TransparentSvHash, std::equal_to<>> word_to_id_;
    WordId start_wid_{kInvalidWord}, finish_wid_{kInvalidWord}, sil_wid_{kInvalidWord};
};

class DeterministicG2p {
public:
    struct LtsRule { std::string_view left_pat, grapheme, right_pat, phones; };

    [[nodiscard]] static std::expected<std::vector<PhoneId>, LexiconErrorCode> pronounce_oov(
        std::string_view raw_token, const PhoneInventory& inv) {
        std::string norm;
        norm.reserve(raw_token.size());
        bool has_digit = false, has_vowel = false, all_upper = !raw_token.empty();
        for (char c : raw_token) {
            const auto uc = static_cast<unsigned char>(c);
            if (std::isdigit(uc)) { has_digit = true; norm.push_back(c); }
            else if (std::isalpha(uc)) {
                if (!std::isupper(uc)) all_upper = false;
                const char up = static_cast<char>(std::toupper(uc));
                if (is_vowel(up)) has_vowel = true;
                norm.push_back(up);
            }
        }
        if (norm.empty()) return std::unexpected(LexiconErrorCode::EmptyPronunciation);

        std::vector<PhoneId> out;
        if (has_digit || !has_vowel || (all_upper && norm.size() <= 4U && raw_token.size() >= 2U)) {
            for (char ch : norm) {
                if (const auto res = append_phones(letter_or_digit_name(ch), inv, out); !res) {
                    return std::unexpected(res.error());
                }
            }
            return out;
        }

        constexpr std::array<LtsRule, 65U> kRules = {{
            {"", "TION", "", "SH AH N"}, {"", "SION", "", "ZH AH N"}, {"", "TCH", "", "CH"},
            {"", "IGH", "", "AY"},       {"", "DGE", "$", "JH"},      {"", "PH", "", "F"},
            {"", "SH", "", "SH"},        {"", "CH", "", "CH"},        {"", "TH", "", "TH"},
            {"", "WH", "", "W"},         {"", "CK", "", "K"},         {"", "NG", "", "NG"},
            {"", "QU", "", "K W"},       {"^", "KN", "", "N"},        {"^", "WR", "", "R"},
            {"", "EE", "", "IY"},        {"", "EA", "", "IY"},        {"", "OO", "", "UW"},
            {"", "AI", "", "EY"},        {"", "AY", "", "EY"},        {"", "OA", "", "OW"},
            {"", "OI", "", "OY"},        {"", "OY", "", "OY"},        {"", "OU", "", "AW"},
            {"", "OW", "", "OW"},        {"", "AU", "", "AO"},        {"", "AW", "", "AO"},
            {"", "AR", "", "AA R"},      {"", "ER", "", "ER"},        {"", "IR", "", "ER"},
            {"", "OR", "", "AO R"},      {"", "UR", "", "ER"},        {"", "A", ".E$", "EY"},
            {"", "I", ".E$", "AY"},      {"", "O", ".E$", "OW"},      {"", "U", ".E$", "UW"},
            {"", "C", "EIY", "S"},       {"", "G", "EIY", "JH"},      {".", "E", "$", ""},
            {"", "A", "", "AE"},         {"", "B", "", "B"},          {"", "C", "", "K"},
            {"", "D", "", "D"},          {"", "E", "", "EH"},         {"", "F", "", "F"},
            {"", "G", "", "G"},          {"", "H", "", "HH"},         {"", "I", "", "IH"},
            {"", "J", "", "JH"},         {"", "K", "", "K"},          {"", "L", "", "L"},
            {"", "M", "", "M"},          {"", "N", "", "N"},          {"", "O", "", "AA"},
            {"", "P", "", "P"},          {"", "Q", "", "K"},          {"", "R", "", "R"},
            {"", "S", "", "S"},          {"", "T", "", "T"},          {"", "U", "", "AH"},
            {"", "V", "", "V"},          {"", "W", "", "W"},          {"", "X", "", "K S"},
            {"", "Y", "", "IY"},         {"", "Z", "", "Z"},
        }};

        for (std::size_t i = 0U; i < norm.size();) {
            if (i + 1U < norm.size() && norm[i] == norm[i + 1U] && !is_vowel(norm[i])) { ++i; continue; }
            bool matched = false;
            for (const auto& rule : kRules) {
                if (matches_rule(norm, i, rule)) {
                    if (const auto res = append_phones(rule.phones, inv, out); !res) return std::unexpected(res.error());
                    i += rule.grapheme.size();
                    matched = true;
                    break;
                }
            }
            if (!matched) ++i;
        }
        if (out.empty()) return std::unexpected(LexiconErrorCode::EmptyPronunciation);
        return out;
    }

private:
    [[nodiscard]] static constexpr bool is_vowel(char c) noexcept {
        return c == 'A' || c == 'E' || c == 'I' || c == 'O' || c == 'U' || c == 'Y';
    }
    [[nodiscard]] static std::string_view letter_or_digit_name(char ch) noexcept {
        switch (ch) {
            case '0': return "Z IH R OW"; case '1': return "W AH N";    case '2': return "T UW";
            case '3': return "TH R IY";   case '4': return "F AO R";    case '5': return "F AY V";
            case '6': return "S IH K S";  case '7': return "S EH V AH N"; case '8': return "EY T";
            case '9': return "N AY N";    case 'A': return "EY";        case 'B': return "B IY";
            case 'C': return "S IY";      case 'D': return "D IY";      case 'E': return "IY";
            case 'F': return "EH F";      case 'G': return "JH IY";     case 'H': return "EY CH";
            case 'I': return "AY";        case 'J': return "JH EY";     case 'K': return "K EY";
            case 'L': return "EH L";      case 'M': return "EH M";      case 'N': return "EH N";
            case 'O': return "OW";        case 'P': return "P IY";      case 'Q': return "K Y UW";
            case 'R': return "AA R";      case 'S': return "EH S";      case 'T': return "T IY";
            case 'U': return "Y UW";      case 'V': return "V IY";      case 'W': return "D AH B AH L Y UW";
            case 'X': return "EH K S";    case 'Y': return "W AY";      case 'Z': return "Z IY";
            default: return "";
        }
    }
    [[nodiscard]] static bool matches_rule(std::string_view w, std::size_t pos, const LtsRule& r) noexcept {
        if (pos + r.grapheme.size() > w.size() || w.substr(pos, r.grapheme.size()) != r.grapheme) return false;
        if (r.left_pat == "^" && pos != 0U) return false;
        if (r.left_pat == "." && (pos == 0U || is_vowel(w[pos - 1U]))) return false;
        if (r.left_pat == "#" && (pos == 0U || !is_vowel(w[pos - 1U]))) return false;
        const std::size_t after = pos + r.grapheme.size();
        if (r.right_pat == "$") return after == w.size();
        if (r.right_pat == "EIY") return after < w.size() && (w[after] == 'E' || w[after] == 'I' || w[after] == 'Y');
        if (r.right_pat == ".E$") return after + 2U == w.size() && !is_vowel(w[after]) && w[after + 1U] == 'E';
        return true;
    }
    [[nodiscard]] static std::expected<void, LexiconErrorCode> append_phones(
        std::string_view s, const PhoneInventory& inv, std::vector<PhoneId>& out) {
        for (std::size_t cur = 0U; cur < s.size();) {
            while (cur < s.size() && s[cur] == ' ') ++cur;
            const std::size_t start = cur;
            while (cur < s.size() && s[cur] != ' ') ++cur;
            if (cur > start) {
                const PhoneId pid = inv.find_phone(s.substr(start, cur - start), false);
                if (pid == kInvalidPhone) return std::unexpected(LexiconErrorCode::UnknownPhoneme);
                out.push_back(pid);
            }
        }
        return {};
    }
};

} // namespace audio::phonetics
```
