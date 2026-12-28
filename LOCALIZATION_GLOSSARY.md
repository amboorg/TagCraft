# TagCraft Localization Glossary

This glossary defines translation standards, Do-Not-Translate (DNT) terms, and canonical UI terminology for **TagCraft** across all 14 supported locales:

`en` (base), `ru`, `uk`, `be`, `de`, `fr`, `es`, `ja`, `zh-Hans`, `th`, `pt-BR`, `ko`, `it`, `pl`.

---

## 1. Style Guidelines

- **Native Apple macOS tone:** concise, clear, idiomatic UI copy matching macOS Human Interface Guidelines. Avoid bureaucratic phrasing or literal word-for-word calques.
- **Button & menu brevity:** keep toolbar/action labels compact so buttons do not truncate in longer languages (`de`, `fr`, `pl`, `uk`, `be`, `ru`).
- **Pluralization:** always use native CLDR plural rules in `Localizable.xcstrings` (`one`/`few`/`many`/`other` for Slavic locales `ru`, `uk`, `be`, `pl`; `one`/`other` for `en`, `de`, `fr`, `es`, `it`, `pt-BR`; `other` for `ja`, `zh-Hans`, `th`, `ko`).
- **Format specifiers:** preserve exact format specifiers (`%@`, `%lld`, `%d`, `%.1f`, `%.2f`) and placeholder tokens (`{track}`, `{artist}`, `{title}`, `{album}`, `{year}`).
- **Typography:** use locale-appropriate ellipses (`…`), quotes, and spacing (e.g., French thin space before `:`).

---

## 2. Do-Not-Translate (DNT)

Keep the following brand names, standards, formats, platforms, and technical tokens untranslated across all 14 languages:

- **Product & Platform:** `TagCraft`, `macOS`, `Finder`, `GitHub`
- **Audio & Tag Standards:** `ID3`, `FLAC`, `AIFF`, `WAV`, `MP3`, `M4A`, `ALAC`, `OGG`, `OPUS`, `BPM`, `Lossless`, `HD`, `URL` / `URLs`
- **Metadata Providers:** `iTunes`, `Apple Music`, `Deezer`, `MusicBrainz`, `Cover Art Archive`
- **Rename / Parse Tokens:** `{track}`, `{artist}`, `{title}`, `{album}`, `{year}`
- **Keyboard Shortcuts:** `⌘O`, `⌘S`, `⌘`, `⇧`

---

## 3. Core UI Terminology

| Concept (EN) | RU | UK | BE | DE | FR | ES | JA | zh-Hans | TH | pt-BR | KO | IT | PL |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Auto-Tag | Автотеги | Автотеги | Аўтатэгі | Auto-Tag | Auto-tag | Autoetiquetar | 自動タグ | 自动标签 | แท็กอัตโนมัติ | Auto-Tag | 자동 태그 | Auto-Tag | Auto-tag |
| Lookup | Найти | Знайти | Знайсці | Suchen | Rechercher | Buscar | 検索 | 查找 | ค้นหา | Buscar | 검색 | Cerca | Szukaj |
| Save | Сохранить | Зберегти | Захаваць | Sichern | Enregistrer | Guardar | 保存 | 保存 | บันทึก | Salvar | 저장 | Salva | Zapisz |
| Revert | Отменить | Скасувати | Скасаваць | Zurücksetzen | Rétablir | Revertir | 元に戻す | 还原 | ย้อนกลับ | Reverter | 되돌리기 | Ripristina | Cofnij |
| Cover Art | Обложка | Обкладинка | Вокладка | Cover | Pochette | Portada | アートワーク | 封面 | ภาพปก | Capa | 앨범 아트 | Copertina | Okładka |
| Batch Edit | Пакетное ред. | Пакетне ред. | Пакетнае рэд. | Stapelbearbeitung | Édition par lot | Edición por lotes | 一括編集 | 批量编辑 | แก้ไขเป็นชุด | Edição em lote | 일괄 편집 | Modifica in blocco | Edycja zbiorcza |
| Match Candidates | Кандидаты | Кандидати | Кандыдаты | Treffer | Correspondances | Coincidencias | 候補 | 匹配候选 | รายการที่ตรงกัน | Correspondências | 일치 후보 | Corrispondenze | Dopasowania |
| Inspector | Инспектор | Інспектор | Інспектар | Inspektor | Inspecteur | Inspector | インスペクタ | 检查器 | ตัวตรวจสอบ | Inspetor | 인스펙터 | Ispettore | Inspektor |
