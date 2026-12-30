(() => {
  const REPO = 'amboorg/TagCraft';
  const FALLBACK_RELEASE_URL = `https://github.com/${REPO}/releases/latest`;
  const STORAGE_KEY = 'tagcraft_lang';

  const translations = {
    en: {
      'nav.features': 'Features',
      'nav.whatsNew': "What's New",
      'nav.install': 'Install',
      'hero.platform': 'macOS 14+ & Windows 10/11 (x64)',
      'hero.title': 'Fast lookup & batch tagging for up to 100+ tracks.',
      'hero.subtitle': 'Drop entire albums, multi-disc box sets, or folders — match tags and 1000×1000 cover art across 5 sources, run batch power tools, review every diff before saving, and write lossless metadata directly to your files.',
      'hero.download': 'Download for macOS',
      'hero.downloadWin': 'Windows',
      'hero.adHocBadge': 'Ad-hoc signed build',
      'hero.adHocHint': 'If macOS Gatekeeper warns on first launch, run in Terminal:',
      'common.copy': 'Copy',
      'common.copied': 'Copied!',
      'showcase.title': 'Real screenshots of TagCraft v1.4.1',
      'showcase.subtitle': 'Native macOS workspace, staged diffs, Tools menu, and all four v1.4 batch power-user sheets.',
      'showcase.tabWorkspace': 'Workspace & Diffs',
      'showcase.tabMenu': 'Tools Menu',
      'showcase.tabParse': 'Tags from Path',
      'showcase.tabReplace': 'Find & Replace',
      'showcase.tabOrganize': 'Organize Folders',
      'showcase.tabExport': 'Export Tracklist',
      'showcase.capWorkspace': 'Staged diffs with modified-field dots, filter pills (All / Modified / No Cover), AcoustID button, Save counter, and custom accent color picker.',
      'showcase.capMenu': 'Unified Tools menu with shortcuts for Parse (⌘⇧P), Find & Replace (⌘⇧F), Organize (⌘⇧M), Rename, Export (⌘⇧E), Clean Junk, and Auto-Number.',
      'showcase.capParse': 'Tags from Filename / Path with template presets, overwrite toggle, and live match preview before staging changes.',
      'showcase.capReplace': 'Batch Find & Replace with safe regex ($1 capture groups), case/whole-word options, and one-click transforms including Swap Artist ↔ Title.',
      'showcase.capOrganize': 'Organize / Move or Copy tracks into template folders with collision preview, path sanitization, and empty folder cleanup.',
      'showcase.capExport': 'Export selected or all tracks to CSV (RFC 4180), M3U8 (#EXTINF), or TXT with live preview and clipboard copy.',
      'features.title': 'Everything you need for a clean music library',
      'features.subtitle': 'Pure Swift & SwiftUI on macOS (zero dependencies) and Tauri + Rust on Windows.',
      'features.batchTitle': 'Batch tagging + 20,000-entry sharded cache (v1.4.1)',
      'features.batchDesc': 'Drop folders or hundreds of tracks and run parallel lookups. A 256-way sharded release cache (20,000 entries / 500 MB, 14-day TTL) with O(log N) LRU pruning handles ~100,000-track libraries in milliseconds.',
      'features.lookupTitle': '5-source & multi-disc lookup',
      'features.lookupDesc': 'Release-First matching across iTunes / Apple Music, Deezer, Discogs (Label & Cat#), MusicBrainz + Cover Art Archive, and optional AcoustID — with box-set multi-disc grouping and Deluxe/Remastered tracking.',
      'features.formatsTitle': 'Lossless byte-exact codecs',
      'features.formatsDesc': 'Writes only edited tag fields with atomic replacement, preserving unknown frames, multi-value order, and FLAC VORBIS_COMMENT blocks byte-for-byte on artwork-only saves.',
      'features.coverTitle': 'HD 1000×1000 Cover Gallery',
      'features.coverDesc': 'Browse high-resolution artwork candidates, apply one cover to an entire album in a click, or drop your own PNG/JPEG image. Filter instantly by All, Modified, or No Cover.',
      'features.toolsTitle': 'Power-user batch tools (v1.4.0)',
      'features.toolsDesc': 'Parse tags from paths (⌘⇧P), batch Find & Replace with regex/transforms (⌘⇧F), Organize/Move to folders (⌘⇧M), Export CSV/M3U8/TXT (⌘⇧E), Rename, Clean Junk, and Auto-Number.',
      'features.nativeTitle': 'macOS & Windows — 14 languages, custom accents, zero telemetry',
      'features.nativeDesc': 'SwiftUI (macOS 14+, Keychain token storage) and Tauri + Rust (Windows 10/11 installer & portable .zip). Light/Dark Mode, 7 accent presets + custom color picker, 14 UI languages, built-in Update Checker, and no accounts or analytics.',
      'changelog.title': "What's new in recent releases",
      'changelog.subtitle': 'Highlights from v1.2.0 through v1.4.1 across macOS and Windows.',
      'changelog.v141Title': 'Scalable 20k release cache',
      'changelog.v141Desc': 'Limits raised to 20,000 entries / 500 MB (14-day TTL), 256-way sharded directory layout, compact _index.v1, and O(log N) LRU pruning (~8–10 ms on 20k entries).',
      'changelog.v140Title': 'Batch power-user tools',
      'changelog.v140Desc': 'Tags from Filename/Path (⌘⇧P), Find & Replace + Transform (⌘⇧F), Organize/Move to Folders (⌘⇧M), and Export Tracklist to CSV, M3U8, or TXT (⌘⇧E).',
      'changelog.v130Title': 'Windows portable build',
      'changelog.v130Desc': 'Standalone portable .zip for Windows 10/11 (x64) with self-contained data folder next to TagCraft.exe and clear read-only folder diagnostics.',
      'changelog.v120Title': 'Multi-disc box sets & cache',
      'changelog.v120Desc': 'Multi-disc box set grouping and matching, local release cache with full macOS/Windows parity, and improved Discogs / AcoustID matching.',
      'install.title': 'Quick Install & FAQ',
      'install.subtitle': 'Up and running on macOS 14+ or Windows 10/11 in under a minute.',
      'install.stepsTitle': 'Install on macOS',
      'install.step1': 'Download the latest <code>TagCraft-*-macOS.zip</code> from GitHub Releases and unzip it.',
      'install.step2': 'Drag <strong>TagCraft.app</strong> into your <strong>Applications</strong> folder.',
      'install.step3': 'On first launch, right-click <strong>TagCraft.app → Open</strong>, or clear the quarantine attribute in Terminal:',
      'install.winTitle': 'Windows 10 / 11 (x64)',
      'install.winNote': 'Install without admin privileges (per-user NSIS setup) or extract the portable .zip with settings stored in a local data/ folder.',
      'faq.title': 'Frequently Asked Questions',
      'faq.q1': 'Does TagCraft re-encode or alter my audio streams?',
      'faq.a1': 'Never. TagCraft only updates metadata containers (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) using atomic file writes, keeping your audio data bit-for-bit intact.',
      'faq.q2': 'Why does macOS show an unidentified developer warning?',
      'faq.a2': 'TagCraft is free, open-source software signed ad-hoc without a paid Apple Developer ID certificate. You can inspect the source code, build it yourself with Xcode, or clear quarantine with the xattr command.',
      'faq.q3': 'Which audio formats are supported?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis, and Opus — native pure-Swift codecs on macOS and Lofty (Rust) on Windows.',
      'faq.q4': 'Are changes written automatically during auto-tag?',
      'faq.a4': 'No. Auto-tag only fills staged drafts and highlights modified fields so you can review candidates or edit tags before pressing Save (⌘S / Ctrl+S).'
    },
    ru: {
      'nav.features': 'Возможности',
      'nav.whatsNew': 'Новое',
      'nav.install': 'Установка',
      'hero.platform': 'macOS 14+ и Windows 10/11 (x64)',
      'hero.title': 'Быстрый поиск и пакетное тегирование до 100+ треков.',
      'hero.subtitle': 'Перетащите альбомы, мультидисковые бокс-сеты или папки — подберите теги и обложки 1000×1000 по 5 источникам, используйте пакетные инструменты, проверьте каждый дифф и сохраните метаданные без перекодирования.',
      'hero.download': 'Скачать для macOS',
      'hero.downloadWin': 'Windows',
      'hero.adHocBadge': 'Локальная подпись (ad-hoc)',
      'hero.adHocHint': 'Если macOS Gatekeeper предупреждает при первом запуске, выполните в Терминале:',
      'common.copy': 'Копировать',
      'common.copied': 'Скопировано',
      'showcase.title': 'Реальные скриншоты TagCraft v1.4.1',
      'showcase.subtitle': 'Нативное окно macOS, превью диффов, меню Tools и все четыре пакетных инструмента v1.4.',
      'showcase.tabWorkspace': 'Рабочее окно',
      'showcase.tabMenu': 'Меню Tools',
      'showcase.tabParse': 'Теги из пути',
      'showcase.tabReplace': 'Поиск и замена',
      'showcase.tabOrganize': 'По папкам',
      'showcase.tabExport': 'Экспорт',
      'showcase.capWorkspace': 'Подсветка изменённых полей, фильтры (All / Modified / No Cover), кнопка AcoustID, счётчик Save и выбор акцентного цвета.',
      'showcase.capMenu': 'Единое меню Tools с хоткеями: Parse (⌘⇧P), Find & Replace (⌘⇧F), Organize (⌘⇧M), Rename, Export (⌘⇧E), очистка и автонумерация.',
      'showcase.capParse': 'Теги из имени файла и пути с шаблонами, режимом перезаписи и живым превью совпадений перед применением.',
      'showcase.capReplace': 'Пакетный Поиск и замена с безопасным regex ($1), регистром/целым словом и быстрыми преобразованиями, включая Swap Artist ↔ Title.',
      'showcase.capOrganize': 'Перенос или копирование треков по шаблону папок с превью коллизий, санитизацией путей и удалением пустых папок.',
      'showcase.capExport': 'Экспорт выбранных или всех треков в CSV (RFC 4180), M3U8 (#EXTINF) и TXT с живым превью и копированием в буфер.',
      'features.title': 'Всё для идеального порядка в медиатеке',
      'features.subtitle': 'Чистый Swift и SwiftUI на macOS (ноль зависимостей) и Tauri + Rust на Windows.',
      'features.batchTitle': 'Пакетная обработка и кэш на 20 000 релизов (v1.4.1)',
      'features.batchDesc': 'Добавляйте целые папки для параллельного поиска. 256-шардовый кэш релизов (20 000 записей / 500 МБ, TTL 14 дней) с O(log N) LRU рассчитан на библиотеки ~100 000 треков.',
      'features.lookupTitle': 'Поиск по 5 базам и мультидискам',
      'features.lookupDesc': 'Release-First подбор по iTunes / Apple Music, Deezer, Discogs (Label и Cat#), MusicBrainz + Cover Art Archive и AcoustID — с группировкой бокс-сетов (Disc 1/2) и учётом Deluxe/Remastered изданий.',
      'features.formatsTitle': 'Кодеки с сохранением байт-в-байт',
      'features.formatsDesc': 'Записывает только изменённые поля с атомарной заменой файлов, сохраняя неизвестные фреймы, порядок multi-value тегов и VORBIS_COMMENT в FLAC при смене только обложки.',
      'features.coverTitle': 'Галерея HD-обложек 1000×1000',
      'features.coverDesc': 'Выбирайте лучшие обложки высокого разрешения, применяйте на весь альбом в один клик или перетаскивайте свои PNG/JPEG. Мгновенные фильтры All / Modified / No Cover.',
      'features.toolsTitle': 'Пакетные инструменты v1.4.0',
      'features.toolsDesc': 'Теги из имени/пути (⌘⇧P), пакетный Поиск и замена с regex (⌘⇧F), Организация по папкам (⌘⇧M), Экспорт в CSV/M3U8/TXT (⌘⇧E), переименование, очистка и автонумерация.',
      'features.nativeTitle': 'macOS и Windows — 14 языков, свои акценты, без телеметрии',
      'features.nativeDesc': 'SwiftUI (macOS 14+, хранение токенов в Keychain) и Tauri + Rust (Windows 10/11 инсталлятор и portable .zip). Light/Dark Mode, 7 пресетов + свой цвет акцента, 14 языков, Update Checker, без аккаунтов и аналитики.',
      'changelog.title': 'Что нового в последних релизах',
      'changelog.subtitle': 'Главные изменения с v1.2.0 по v1.4.1 для macOS и Windows.',
      'changelog.v141Title': 'Масштабируемый кэш на 20k релизов',
      'changelog.v141Desc': 'Лимиты подняты до 20 000 записей / 500 МБ (TTL 14 дней), 256-шардовая структура, компактный индекс _index.v1 и очистка LRU за ~8–10 мс.',
      'changelog.v140Title': 'Пакетные инструменты для медиатеки',
      'changelog.v140Desc': 'Теги из пути (⌘⇧P), Поиск и замена + преобразования (⌘⇧F), Раскладка по папкам (⌘⇧M) и Экспорт треклиста в CSV, M3U8 и TXT (⌘⇧E).',
      'changelog.v130Title': 'Portable-версия для Windows',
      'changelog.v130Desc': 'Отдельный portable .zip для Windows 10/11 (x64): настройки, токены и кэш лежат в папке data рядом с TagCraft.exe.',
      'changelog.v120Title': 'Бокс-сеты и локальный кэш',
      'changelog.v120Desc': 'Группировка и подбор мультидисковых изданий, локальный кэш релизов с паритетом macOS/Windows и улучшенный матчинг Discogs / AcoustID.',
      'install.title': 'Быстрая установка и FAQ',
      'install.subtitle': 'Готово к работе на macOS 14+ и Windows 10/11 меньше чем за минуту.',
      'install.stepsTitle': 'Установка на macOS',
      'install.step1': 'Скачайте последний архив <code>TagCraft-*-macOS.zip</code> из GitHub Releases и распакуйте его.',
      'install.step2': 'Перетащите <strong>TagCraft.app</strong> в папку <strong>Программы (Applications)</strong>.',
      'install.step3': 'При первом запуске нажмите правой кнопкой <strong>TagCraft.app → Открыть</strong> или снимите карантин в Терминале:',
      'install.winTitle': 'Windows 10 / 11 (x64)',
      'install.winNote': 'Установка без прав администратора (user-scope NSIS) или portable .zip с хранением настроек в локальной папке data/.',
      'faq.title': 'Частые вопросы',
      'faq.q1': 'Перекодирует ли TagCraft мои аудиофайлы?',
      'faq.a1': 'Никогда. TagCraft обновляет только контейнеры метаданных (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) с атомарной записью — аудиопоток остаётся бит-в-бит неизменным.',
      'faq.q2': 'Почему macOS предупреждает о неизвестном разработчике?',
      'faq.a2': 'TagCraft — бесплатное приложение с открытым исходным кодом и ad-hoc подписью без платного сертификата Apple Developer ID. Вы можете проверить код, собрать его в Xcode или снять карантин командой xattr.',
      'faq.q3': 'Какие аудиоформаты поддерживаются?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis и Opus — нативные pure-Swift кодеки на macOS и Lofty (Rust) на Windows.',
      'faq.q4': 'Записываются ли теги сразу при автопоиске?',
      'faq.a4': 'Нет. Автопоиск заполняет черновики и подсвечивает изменённые поля — на диск изменения попадают только после нажатия «Сохранить» (⌘S / Ctrl+S).'
    },
    uk: {
      'nav.features': 'Можливості',
      'nav.install': 'Встановлення',
      'hero.platform': 'macOS 14+ · Apple Silicon та Intel',
      'hero.title': 'Швидкий пошук і пакетне тегування до 100+ треків.',
      'hero.subtitle': 'Перетягніть альбоми або папки, автоматично знайдіть точні теги й обкладинки 1000×1000 за секунди, перевірте кожну зміну перед збереженням і запишіть метадані без перекодування аудіо.',
      'hero.download': 'Завантажити для macOS',
      'hero.adHocBadge': 'Локальний підпис (ad-hoc)',
      'hero.adHocHint': 'Якщо macOS Gatekeeper попереджає при першому запуску, виконайте в Терміналі:',
      'common.copy': 'Копіювати',
      'common.copied': 'Скопійовано',
      'showcase.title': 'Нативний інтерфейс macOS, створений для швидкості',
      'showcase.subtitle': 'Перемикайте вкладки, щоб переглянути пакетну роботу, порівняння кандидатів і галерею HD-обкладинок.',
      'showcase.tabWorkspace': 'Пакетна робота',
      'showcase.tabInspector': 'Кандидати й зміни',
      'showcase.tabCovers': 'Галерея HD-обкладинок',
      'features.title': 'Усе для ідеального порядку в медіатеці',
      'features.subtitle': 'Написано на чистому Swift та SwiftUI без жодної сторонньої залежності.',
      'features.batchTitle': 'Пакетна обробка до 100+ треків за раз',
      'features.batchDesc': 'Додавайте цілі папки й запускайте паралельний пошук (до 10 потоків). Обкладинки кешуються на весь альбом, тож обробка триває секунди.',
      'features.lookupTitle': 'Розумний пошук у трьох базах',
      'features.lookupDesc': 'Пошук в iTunes / Apple Music, Deezer (BPM та електронна музика) і MusicBrainz + Cover Art Archive з урахуванням тривалості та очищенням сміття.',
      'features.formatsTitle': 'Нативні кодеки без втрат',
      'features.formatsDesc': 'Читання й запис за специфікаціями з атомарною заміною файлів і без перекодування аудіопотоку.',
      'features.coverTitle': 'Галерея HD-обкладинок 1000×1000',
      'features.coverDesc': 'Обирайте обкладинки високої роздільності, застосовуйте на весь альбом в один клік або перетягуйте власні PNG/JPEG.',
      'features.toolsTitle': 'Пакетні інструменти й мініплеєр',
      'features.toolsDesc': 'Теги з імені файлу за шаблоном, перейменування файлів із тегів із прев’ю, очищення сміття, автонумерація та прослуховування по Space.',
      'features.nativeTitle': 'Нативний macOS UI — безкоштовно, відкрито, без телеметрії',
      'features.nativeDesc': 'Чистий SwiftUI для macOS 14+. Без Electron, акаунтів, підписок і аналітики. Усі зміни підсвічуються та записуються лише після ⌘S.',
      'install.title': 'Швидке встановлення та FAQ',
      'install.subtitle': 'Готово до роботи на macOS 14+ менш ніж за хвилину.',
      'install.stepsTitle': 'Встановлення на macOS',
      'install.step1': 'Завантажте останній архів <code>TagCraft-*-macOS.zip</code> із GitHub Releases та розпакуйте його.',
      'install.step2': 'Перетягніть <strong>TagCraft.app</strong> у папку <strong>Програми (Applications)</strong>.',
      'install.step3': 'При першому запуску натисніть правою кнопкою <strong>TagCraft.app → Відкрити</strong> або зніміть карантин у Терміналі:',
      'install.winNote': 'Потрібна версія для Windows? Інсталятор і portable .zip для Windows 10/11 (x64) також доступні у GitHub Releases.',
      'faq.title': 'Часті запитання',
      'faq.q1': 'Чи перекодовує TagCraft мої аудіофайли?',
      'faq.a1': 'Ніколи. TagCraft оновлює лише контейнери метаданих (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) з атомарним записом — аудіопотік залишається біт-в-біт незмінним.',
      'faq.q2': 'Чому macOS попереджає про невідомого розробника?',
      'faq.a2': 'TagCraft — безкоштовна програма з відкритим кодом і ad-hoc підписом без платного сертифіката Apple Developer ID. Ви можете перевірити код, зібрати її в Xcode або зняти карантин командою xattr.',
      'faq.q3': 'Які аудіоформати підтримуються?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis та Opus — усі реалізовані нативними pure-Swift кодеками.',
      'faq.q4': 'Чи записуються теги одразу під час автопошуку?',
      'faq.a4': 'Ні. Автопошук заповнює чернетки й підсвічує змінені поля — на диск зміни потрапляють лише після натискання «Зберегти» (⌘S).'
    },
    be: {
      'nav.features': 'Магчымасці',
      'nav.install': 'Усталяванне',
      'hero.platform': 'macOS 14+ · Apple Silicon і Intel',
      'hero.title': 'Хуткі пошук і пакетнае тэгаванне да 100+ трэкаў.',
      'hero.subtitle': 'Перацягніце альбомы або папкі, аўтаматычна падбярыце дакладныя тэгі і вокладкі 1000×1000 за секунды, праверце кожную змену перад захаваннем і запішыце метаданыя без перакадзіравання аўдыя.',
      'hero.download': 'Спампаваць для macOS',
      'hero.adHocBadge': 'Лакальны подпіс (ad-hoc)',
      'hero.adHocHint': 'Калі macOS Gatekeeper папярэджвае пры першым запуску, выканайце ў Тэрмінале:',
      'common.copy': 'Капіяваць',
      'common.copied': 'Скапіявана',
      'showcase.title': 'Натыўны інтэрфейс macOS, створаны для хуткасці',
      'showcase.subtitle': 'Пераключайце ўкладкі, каб убачыць пакетную працу, параўнанне кандыдатаў і галерэю HD-вокладак.',
      'showcase.tabWorkspace': 'Пакетная праца',
      'showcase.tabInspector': 'Кандыдаты і змены',
      'showcase.tabCovers': 'Галерэя HD-вокладак',
      'features.title': 'Усё для ідэальнага парадку ў медыятэцы',
      'features.subtitle': 'Напісана на чыстым Swift і SwiftUI без адзінай старонняй залежнасці.',
      'features.batchTitle': 'Пакетная апрацоўка да 100+ трэкаў за раз',
      'features.batchDesc': 'Дадавайце цэлыя папкі і запускайце паралельны пошук (да 10 патокаў). Вокладкі кэшуюцца на ўвесь альбом.',
      'features.lookupTitle': 'Разумны пошук па трох базах',
      'features.lookupDesc': 'Пошук па iTunes / Apple Music, Deezer (BPM і электроніка) і MusicBrainz + Cover Art Archive з улікам працягласці.',
      'features.formatsTitle': 'Натыўныя кодэкі без страт',
      'features.formatsDesc': 'Чытанне і запіс па спецыфікацыях з атамарнай заменай файлаў і без перакадзіравання аўдыя.',
      'features.coverTitle': 'Галерэя HD-вокладак 1000×1000',
      'features.coverDesc': 'Выбірайце вокладкі высокага разрознення, прымяняйце на ўвесь альбом у адзін клік або перацягвайце свае PNG/JPEG.',
      'features.toolsTitle': 'Пакетныя прылады і мініплэер',
      'features.toolsDesc': 'Тэгі з імя файла па шаблоне, перайменаванне файлаў з тэгаў, ачыстка смецця, аўтанумарацыя і праслухоўванне па Space.',
      'features.nativeTitle': 'Натыўны macOS UI — бясплатна, адкрыта, без тэлеметрыі',
      'features.nativeDesc': 'Чысты SwiftUI для macOS 14+. Без Electron, акаўнтаў, падпісак і аналітыкі. Усе змены запісваюцца толькі па ⌘S.',
      'install.title': 'Хуткае ўсталяванне і FAQ',
      'install.subtitle': 'Гатова да працы на macOS 14+ менш чым за хвіліну.',
      'install.stepsTitle': 'Усталяванне на macOS',
      'install.step1': 'Спампуйце апошні архіў <code>TagCraft-*-macOS.zip</code> з GitHub Releases і распакуйце яго.',
      'install.step2': 'Перацягніце <strong>TagCraft.app</strong> у папку <strong>Праграмы (Applications)</strong>.',
      'install.step3': 'Пры першым запуску націсніце правай кнопкай <strong>TagCraft.app → Адкрыць</strong> або здыміце каранцін у Тэрмінале:',
      'install.winNote': 'Патрэбна версія для Windows? Усталёўшчык і portable .zip для Windows 10/11 (x64) таксама даступныя ў GitHub Releases.',
      'faq.title': 'Частыя пытанні',
      'faq.q1': 'Ці перакадзіруе TagCraft мае аўдыяфайлы?',
      'faq.a1': 'Ніколі. TagCraft абнаўляе толькі кантэйнеры метаданых (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) з атамарным запісам.',
      'faq.q2': 'Чаму macOS папярэджвае пра невядомага распрацоўшчыка?',
      'faq.a2': 'TagCraft — бясплатная праграма з адкрытым кодам і ad-hoc подпісам без платнага сертыфіката Apple Developer ID.',
      'faq.q3': 'Якія аўдыяфарматы падтрымліваюцца?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis і Opus — усе натыўнымі pure-Swift кодэкамі.',
      'faq.q4': 'Ці запісваюцца тэгі адразу пры аўтапошуку?',
      'faq.a4': 'Не. Аўтапошук запаўняе чарнавікі і падсвятляе змененыя палі — на дыск яны запісваюцца толькі па ⌘S.'
    },
    de: {
      'nav.features': 'Funktionen',
      'nav.install': 'Installation',
      'hero.platform': 'macOS 14+ · Apple Silicon & Intel',
      'hero.title': 'Schnelle Suche & Stapel-Tagging für über 100 Titel.',
      'hero.subtitle': 'Ziehe ganze Alben oder Ordner hinein, finde in Sekunden präzise Tags und 1000×1000-Cover, prüfe jede Änderung vor dem Sichern und schreibe verlustfreie Metadaten direkt in deine Dateien.',
      'hero.download': 'Für macOS laden',
      'hero.adHocBadge': 'Ad-hoc-signierter Build',
      'hero.adHocHint': 'Falls macOS Gatekeeper beim ersten Start warnt, führe im Terminal aus:',
      'common.copy': 'Kopieren',
      'common.copied': 'Kopiert',
      'showcase.title': 'Nativer macOS-Arbeitsbereich für maximale Geschwindigkeit',
      'showcase.subtitle': 'Wechsle die Ansichten für Stapel-Auto-Tagging, Änderungsvergleich und die HD-Cover-Galerie.',
      'showcase.tabWorkspace': 'Stapel-Ansicht',
      'showcase.tabInspector': 'Treffer & Diffs',
      'showcase.tabCovers': 'HD-Cover-Galerie',
      'features.title': 'Alles für eine makellose Musikmediathek',
      'features.subtitle': 'In reinem Swift & SwiftUI entwickelt — ganz ohne Drittanbieter-Abhängigkeiten.',
      'features.batchTitle': 'Stapel-Tagging für 100+ Titel gleichzeitig',
      'features.batchDesc': 'Ordner oder hunderte Titel ablegen und parallel suchen (bis zu 10 Threads). Albumcover werden pro Release zwischengespeichert.',
      'features.lookupTitle': 'Smarte Suche über drei Quellen',
      'features.lookupDesc': 'Abgleich über iTunes / Apple Music, Deezer (BPM & Elektronik) sowie MusicBrainz + Cover Art Archive mit Laufzeit-Bewertung.',
      'features.formatsTitle': 'Verlustfreie Pure-Swift-Codecs',
      'features.formatsDesc': 'Liest und schreibt standardkonforme Tags mit atomarem Dateiersatz — ohne jegliche Neukodierung des Audios.',
      'features.coverTitle': 'HD 1000×1000 Cover-Galerie',
      'features.coverDesc': 'Durchsuche hochauflösende Cover, wende ein Cover per Klick auf ein ganzes Album an oder ziehe eigene PNG/JPEG-Dateien hinein.',
      'features.toolsTitle': 'Stapel-Tools & Live-Vorschau',
      'features.toolsDesc': 'Tags aus Dateinamen lesen, Dateien nach Tags umbenennen, Datenmüll entfernen, automatisch nummerieren und per Leertaste vorhören.',
      'features.nativeTitle': 'Nativer macOS UI — kostenlos, Open Source, null Telemetrie',
      'features.nativeDesc': 'Gebaut mit SwiftUI für macOS 14+. Kein Electron, kein Konto, kein Abo, keine Analyse. Jede Änderung wird erst bei ⌘S gespeichert.',
      'install.title': 'Schnellinstallation & FAQ',
      'install.subtitle': 'In unter einer Minute startklar auf macOS 14+.',
      'install.stepsTitle': 'Auf macOS installieren',
      'install.step1': 'Lade die neueste <code>TagCraft-*-macOS.zip</code> aus GitHub Releases und entpacke sie.',
      'install.step2': 'Ziehe <strong>TagCraft.app</strong> in den Ordner <strong>Programme (Applications)</strong>.',
      'install.step3': 'Beim ersten Start Rechtsklick auf <strong>TagCraft.app → Öffnen</strong> oder Quarantäne im Terminal entfernen:',
      'install.winNote': 'Windows benötigt? Ein nativer Installer und ein portables .zip für Windows 10/11 (x64) sind ebenfalls in GitHub Releases verfügbar.',
      'faq.title': 'Häufige Fragen',
      'faq.q1': 'Kodiert TagCraft meine Audiodateien neu?',
      'faq.a1': 'Niemals. TagCraft aktualisiert nur Metadaten-Container (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) per atomarem Schreibvorgang.',
      'faq.q2': 'Warum zeigt macOS eine Warnung vor einem nicht verifizierten Entwickler?',
      'faq.a2': 'TagCraft ist kostenlose Open-Source-Software mit Ad-hoc-Signatur ohne kostenpflichtige Apple Developer ID.',
      'faq.q3': 'Welche Audioformate werden unterstützt?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis und Opus — alle mit nativen Pure-Swift-Codecs.',
      'faq.q4': 'Werden Änderungen beim Auto-Tagging sofort gespeichert?',
      'faq.a4': 'Nein. Auto-Tagging erstellt nur Entwürfe und markiert geänderte Felder, bis du Sichern (⌘S) drückst.'
    },
    fr: {
      'nav.features': 'Fonctionnalités',
      'nav.install': 'Installation',
      'hero.platform': 'macOS 14+ · Apple Silicon & Intel',
      'hero.title': 'Recherche rapide et taggage par lot jusqu’à 100+ morceaux.',
      'hero.subtitle': 'Déposez des albums ou dossiers entiers, trouvez des tags précis et des pochettes 1000×1000 en quelques secondes, vérifiez chaque champ modifié avant d’enregistrer sans réencoder l’audio.',
      'hero.download': 'Télécharger pour macOS',
      'hero.adHocBadge': 'Signature locale (ad-hoc)',
      'hero.adHocHint': 'Si macOS Gatekeeper affiche un avertissement au premier lancement, exécutez dans Terminal :',
      'common.copy': 'Copier',
      'common.copied': 'Copié',
      'showcase.title': 'Espace macOS natif conçu pour la vitesse',
      'showcase.subtitle': 'Changez d’onglet pour explorer le taggage par lot, les correspondances et la galerie de pochettes HD.',
      'showcase.tabWorkspace': 'Espace par lot',
      'showcase.tabInspector': 'Correspondances & Diffs',
      'showcase.tabCovers': 'Galerie HD',
      'features.title': 'Tout ce qu’il faut pour une bibliothèque musicale impeccable',
      'features.subtitle': 'Développé en Swift & SwiftUI pur, sans aucune dépendance tierce.',
      'features.batchTitle': 'Taggage par lot jusqu’à 100+ morceaux à la fois',
      'features.batchDesc': 'Déposez des dossiers entiers et lancez des recherches parallèles (jusqu’à 10 tâches simultanées) avec mise en cache des pochettes.',
      'features.lookupTitle': 'Recherche multi-sources intelligente',
      'features.lookupDesc': 'Compare iTunes / Apple Music, Deezer (BPM & électro) et MusicBrainz + Cover Art Archive avec score basé sur la durée.',
      'features.formatsTitle': 'Codecs Pure-Swift sans perte',
      'features.formatsDesc': 'Lit et écrit des tags conformes aux standards avec écriture atomique et zéro réencodage audio.',
      'features.coverTitle': 'Galerie de pochettes HD 1000×1000',
      'features.coverDesc': 'Parcourez les pochettes HD, appliquez-en une à tout un album en un clic ou glissez votre propre PNG/JPEG.',
      'features.toolsTitle': 'Outils par lot & aperçu en direct',
      'features.toolsDesc': 'Tags depuis le nom de fichier, renommage avec aperçu, nettoyage des parasites, numérotation auto et mini-lecteur (Espace).',
      'features.nativeTitle': 'Interface macOS native — gratuite, open source, zéro télémétrie',
      'features.nativeDesc': 'SwiftUI pur pour macOS 14+. Sans Electron, sans compte, sans abonnement. Rien n’est écrit avant ⌘S.',
      'install.title': 'Installation rapide & FAQ',
      'install.subtitle': 'Prêt sur macOS 14+ en moins d’une minute.',
      'install.stepsTitle': 'Installer sur macOS',
      'install.step1': 'Téléchargez la dernière archive <code>TagCraft-*-macOS.zip</code> sur GitHub Releases et décompressez-la.',
      'install.step2': 'Glissez <strong>TagCraft.app</strong> dans le dossier <strong>Applications</strong>.',
      'install.step3': 'Au premier lancement, clic droit sur <strong>TagCraft.app → Ouvrir</strong>, ou supprimez la quarantaine dans Terminal :',
      'install.winNote': 'Sur Windows ? Un installateur natif et une archive portable .zip Windows 10/11 (x64) sont également disponibles sur GitHub Releases.',
      'faq.title': 'Questions fréquentes',
      'faq.q1': 'TagCraft réencode-t-il mes fichiers audio ?',
      'faq.a1': 'Jamais. TagCraft met uniquement à jour les conteneurs de métadonnées (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) par écriture atomique.',
      'faq.q2': 'Pourquoi macOS affiche-t-il un avertissement de développeur non identifié ?',
      'faq.a2': 'TagCraft est un logiciel libre gratuit signé en ad-hoc sans certificat Apple Developer ID payant.',
      'faq.q3': 'Quels formats audio sont pris en charge ?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis et Opus — tous gérés en Swift pur.',
      'faq.q4': 'Les modifications sont-elles enregistrées automatiquement ?',
      'faq.a4': 'Non. L’auto-tag prépare des brouillons et met en évidence les champs modifiés jusqu’à ce que vous appuyiez sur ⌘S.'
    },
    es: {
      'nav.features': 'Funciones',
      'nav.install': 'Instalación',
      'hero.platform': 'macOS 14+ · Apple Silicon e Intel',
      'hero.title': 'Búsqueda rápida y etiquetado por lotes de más de 100 pistas.',
      'hero.subtitle': 'Arrastra álbumes o carpetas enteras, encuentra etiquetas precisas y portadas 1000×1000 en segundos, revisa cada cambio antes de guardar y escribe metadatos sin recodificar el audio.',
      'hero.download': 'Descargar para macOS',
      'hero.adHocBadge': 'Firma local (ad-hoc)',
      'hero.adHocHint': 'Si macOS Gatekeeper avisa al abrirla por primera vez, ejecuta en Terminal:',
      'common.copy': 'Copiar',
      'common.copied': 'Copiado',
      'showcase.title': 'Espacio nativo de macOS diseñado para la velocidad',
      'showcase.subtitle': 'Cambia de vista para explorar el autoetiquetado por lotes, candidatos y la galería de portadas HD.',
      'showcase.tabWorkspace': 'Trabajo por lotes',
      'showcase.tabInspector': 'Candidatos y cambios',
      'showcase.tabCovers': 'Galería HD',
      'features.title': 'Todo lo necesario para una biblioteca musical impecable',
      'features.subtitle': 'Creado en Swift y SwiftUI puros, con cero dependencias externas.',
      'features.batchTitle': 'Etiquetado por lotes de más de 100 pistas a la vez',
      'features.batchDesc': 'Arrastra carpetas completas y ejecuta búsquedas en paralelo (hasta 10 hilos) con caché de portadas por álbum.',
      'features.lookupTitle': 'Búsqueda inteligente en tres fuentes',
      'features.lookupDesc': 'Busca en iTunes / Apple Music, Deezer (BPM y electrónica) y MusicBrainz + Cover Art Archive según duración.',
      'features.formatsTitle': 'Códecs Pure-Swift sin pérdidas',
      'features.formatsDesc': 'Lee y escribe etiquetas estándar con reemplazo atómico de archivos y cero recodificación de audio.',
      'features.coverTitle': 'Galería de portadas HD 1000×1000',
      'features.coverDesc': 'Explora portadas en alta resolución, aplica una portada a todo un álbum en un clic o arrastra tu propio PNG/JPEG.',
      'features.toolsTitle': 'Herramientas por lotes y vista previa',
      'features.toolsDesc': 'Etiquetas desde nombre de archivo, renombrado con vista previa, limpieza de basura, autonumeración y mini reproductor (Espacio).',
      'features.nativeTitle': 'UI nativa de macOS — gratis, open source, cero telemetría',
      'features.nativeDesc': 'SwiftUI puro para macOS 14+. Sin Electron, sin cuentas, sin suscripciones. Todo cambio se resalta hasta pulsar ⌘S.',
      'install.title': 'Instalación rápida y FAQ',
      'install.subtitle': 'Listo en macOS 14+ en menos de un minuto.',
      'install.stepsTitle': 'Instalar en macOS',
      'install.step1': 'Descarga el último <code>TagCraft-*-macOS.zip</code> desde GitHub Releases y descomprímelo.',
      'install.step2': 'Arrastra <strong>TagCraft.app</strong> a la carpeta <strong>Aplicaciones</strong>.',
      'install.step3': 'Al abrirla por primera vez, clic derecho en <strong>TagCraft.app → Abrir</strong> o quita la cuarentena en Terminal:',
      'install.winNote': '¿Buscas Windows? También hay un instalador nativo y un .zip portable para Windows 10/11 (x64) en GitHub Releases.',
      'faq.title': 'Preguntas frecuentes',
      'faq.q1': '¿TagCraft recodifica o altera mi audio?',
      'faq.a1': 'Nunca. TagCraft solo actualiza los contenedores de metadatos (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) mediante escritura atómica.',
      'faq.q2': '¿Por qué macOS muestra una advertencia de desarrollador no identificado?',
      'faq.a2': 'TagCraft es software libre gratuito con firma ad-hoc sin certificado de pago Apple Developer ID.',
      'faq.q3': '¿Qué formatos de audio son compatibles?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis y Opus — todos con códecs nativos en Swift.',
      'faq.q4': '¿Los cambios se guardan automáticamente al autoetiquetar?',
      'faq.a4': 'No. El autoetiquetado solo rellena borradores y resalta cambios hasta que pulses Guardar (⌘S).'
    },
    ja: {
      'nav.features': '機能',
      'nav.install': 'インストール',
      'hero.platform': 'macOS 14+ · Apple Silicon & Intel',
      'hero.title': '100曲以上を高速検索＆一括タグ編集。',
      'hero.subtitle': 'アルバムやフォルダをドロップするだけで、正確なタグと1000×1000の高解像度アートワークを数秒で取得。保存前にすべての変更差分を確認し、音声を再エンコードせずロスレスで書き込みます。',
      'hero.download': 'macOS版をダウンロード',
      'hero.adHocBadge': 'Ad-hoc署名ビルド',
      'hero.adHocHint': '初回起動時にmacOS Gatekeeperの警告が出る場合は、ターミナルで実行してください：',
      'common.copy': 'コピー',
      'common.copied': 'コピー済み',
      'showcase.title': '高速動作を追求したネイティブmacOSワークスペース',
      'showcase.subtitle': 'タブを切り替えて、一括自動タグ付け、候補比較、HDカバーギャラリーを確認できます。',
      'showcase.tabWorkspace': '一括ワークスペース',
      'showcase.tabInspector': '候補と差分',
      'showcase.tabCovers': 'HDカバーギャラリー',
      'features.title': '美しい音楽ライブラリのためのすべて',
      'features.subtitle': 'サードパーティ依存ゼロ、純粋なSwift & SwiftUIで設計。',
      'features.batchTitle': '100曲以上をまとめて一括タグ付け',
      'features.batchDesc': 'フォルダごとドロップして最大10並列で高速検索。アートワークはアルバム単位でキャッシュされ数秒で完了します。',
      'features.lookupTitle': '3つのデータベースを横断検索',
      'features.lookupDesc': 'iTunes / Apple Music、Deezer（BPM・エレクトロニック）、MusicBrainz + Cover Art Archiveを再生時間スコア付きで照合。',
      'features.formatsTitle': 'ロスレス純Swiftコーデック',
      'features.formatsDesc': '音声データを一切再エンコードせず、アトミック書き込みで仕様準拠のタグを安全に保存。',
      'features.coverTitle': 'HD 1000×1000 カバーギャラリー',
      'features.coverDesc': '高解像度アートワーク候補を一覧表示し、ワンクリックでアルバム全体に適用。独自画像のドロップにも対応。',
      'features.toolsTitle': '一括ツール＆ミニプレイヤー',
      'features.toolsDesc': 'ファイル名からタグ抽出、タグからリネーム、不要文字クリーニング、連番付与、Spaceキーでの試聴に対応。',
      'features.nativeTitle': 'ネイティブmacOS UI — 無料・オープンソース・テレメトリなし',
      'features.nativeDesc': 'macOS 14+向けSwiftUI製。Electron・アカウント・サブスク不要。⌘Sを押すまでファイルは変更されません。',
      'install.title': 'クイックインストール & FAQ',
      'install.subtitle': 'macOS 14+で1分以内に使い始められます。',
      'install.stepsTitle': 'macOSへのインストール',
      'install.step1': 'GitHub Releasesから最新の <code>TagCraft-*-macOS.zip</code> をダウンロードして解凍します。',
      'install.step2': '<strong>TagCraft.app</strong> を <strong>アプリケーション</strong> フォルダへドラッグします。',
      'install.step3': '初回起動時は右クリックから <strong>開く</strong> を選ぶか、ターミナルで検疫属性を解除してください：',
      'install.winNote': 'Windowsをお使いですか？Windows 10/11 (x64) インストーラーとポータブル .zip 版もGitHub Releasesにあります。',
      'faq.title': 'よくある質問',
      'faq.q1': 'オーディオデータは再エンコードされますか？',
      'faq.a1': 'いいえ。メタデータコンテナ（ID3v2、Vorbis Comments、MP4 ilst、RIFF INFO）のみをアトミックに更新し、音声はビット単位で保持されます。',
      'faq.q2': '未確認の開発元の警告が出るのはなぜですか？',
      'faq.a2': '無料のオープンソースアプリとして有料Apple Developer IDを使わずad-hoc署名しているためです。',
      'faq.q3': '対応しているオーディオ形式は？',
      'faq.a3': 'MP3、FLAC、M4A / MP4 / ALAC、WAV、AIFF、OGG Vorbis、Opusに対応しています。',
      'faq.q4': '自動タグ付けで即座にファイルが上書きされますか？',
      'faq.a4': 'いいえ。変更は下書きとしてハイライトされ、保存（⌘S）を押すまでディスクには書き込まれません。'
    },
    'zh-Hans': {
      'nav.features': '功能',
      'nav.install': '安装',
      'hero.platform': 'macOS 14+ · Apple Silicon 与 Intel',
      'hero.title': '快速匹配并批量编辑 100+ 首曲目标签。',
      'hero.subtitle': '拖入整张专辑或文件夹，几秒内自动匹配精准标签与 1000×1000 高清封面，保存前逐项预览差异，无损写入音频元数据，绝不重编码音频。',
      'hero.download': '下载 macOS 版',
      'hero.adHocBadge': '本地签名版本 (ad-hoc)',
      'hero.adHocHint': '如果首次打开时 macOS Gatekeeper 弹出提示，请在终端运行：',
      'common.copy': '复制',
      'common.copied': '已复制',
      'showcase.title': '为速度而生的原生 macOS 工作区',
      'showcase.subtitle': '切换标签页预览批量自动匹配、候选对比以及高清封面图库。',
      'showcase.tabWorkspace': '批量工作区',
      'showcase.tabInspector': '候选与差异',
      'showcase.tabCovers': '高清封面图库',
      'features.title': '打造整洁音乐库所需的一切',
      'features.subtitle': '纯 Swift 与 SwiftUI 原生开发，零第三方依赖。',
      'features.batchTitle': '一次批量处理 100+ 首曲目',
      'features.batchDesc': '支持拖入整个文件夹并开启最多 10 线程并行检索，专辑封面自动缓存，数秒完成。',
      'features.lookupTitle': '三大元数据来源智能匹配',
      'features.lookupDesc': '综合检索 iTunes / Apple Music、Deezer（含 BPM 与电子乐库）及 MusicBrainz + Cover Art Archive。',
      'features.formatsTitle': '纯 Swift 无损编解码器',
      'features.formatsDesc': '严格遵循标准读写元数据并采用原子替换写入，音频流比特级无损。',
      'features.coverTitle': '1000×1000 高清封面图库',
      'features.coverDesc': '浏览高清封面候选，一键应用至整张专辑，也支持直接拖入自定义 PNG/JPEG 图片。',
      'features.toolsTitle': '批量工具与迷你播放器',
      'features.toolsDesc': '从文件名提取标签、按标签实时预览重命名、清理杂项、自动编号及空格键试听。',
      'features.nativeTitle': '原生 macOS 界面 — 免费、开源、零遥测',
      'features.nativeDesc': '专为 macOS 14+ 打造。无 Electron、无账号、无订阅、无追踪。所有修改高亮暂存，按下 ⌘S 才写入磁盘。',
      'install.title': '快速安装与常见问题',
      'install.subtitle': '在 macOS 14+ 上一分钟内即可上手。',
      'install.stepsTitle': '在 macOS 上安装',
      'install.step1': '从 GitHub Releases 下载最新的 <code>TagCraft-*-macOS.zip</code> 并解压。',
      'install.step2': '将 <strong>TagCraft.app</strong> 拖入 <strong>应用程序 (Applications)</strong> 文件夹。',
      'install.step3': '首次启动右键点击 <strong>TagCraft.app → 打开</strong>，或在终端清除隔离属性：',
      'install.winNote': '需要 Windows 版本？GitHub Releases 中也提供原生 Windows 10/11 (x64) 安装包和便携版 .zip。',
      'faq.title': '常见问题',
      'faq.q1': 'TagCraft 会重新编码或改变音质吗？',
      'faq.a1': '绝不会。TagCraft 仅通过原子写入更新元数据容器（ID3v2、Vorbis Comments、MP4 ilst、RIFF INFO），音频数据完全保持原样。',
      'faq.q2': '为什么 macOS 会提示未识别的开发者？',
      'faq.a2': 'TagCraft 是免费开源软件，采用本地 ad-hoc 签名而未使用付费 Apple Developer ID 证书。',
      'faq.q3': '支持哪些音频格式？',
      'faq.a3': '支持 MP3、FLAC、M4A / MP4 / ALAC、WAV、AIFF、OGG Vorbis 和 Opus。',
      'faq.q4': '自动匹配时会直接覆盖原文件吗？',
      'faq.a4': '不会。自动匹配仅填充草稿并高亮更改字段，按下保存 (⌘S) 后才会写入磁盘。'
    },
    th: {
      'nav.features': 'ฟีเจอร์',
      'nav.install': 'การติดตั้ง',
      'hero.platform': 'macOS 14+ · Apple Silicon และ Intel',
      'hero.title': 'ค้นหาและใส่แท็กแบบกลุ่มได้รวดเร็วกว่า 100+ เพลง',
      'hero.subtitle': 'ลากอัลบั้มหรือโฟลเดอร์มาวาง จับคู่แท็กที่แม่นยำและภาพปก 1000×1000 ในไม่กี่วินาที ตรวจสอบทุกฟิลด์ก่อนบันทึก และเขียนเมตาดาตาแบบไม่สูญเสียคุณภาพเสียง',
      'hero.download': 'ดาวน์โหลดสำหรับ macOS',
      'hero.adHocBadge': 'บิลด์ลงชื่อแบบ Ad-hoc',
      'hero.adHocHint': 'หาก macOS Gatekeeper แจ้งเตือนในการเปิดครั้งแรก ให้รันคำสั่งใน Terminal:',
      'common.copy': 'คัดลอก',
      'common.copied': 'คัดลอกแล้ว',
      'showcase.title': 'พื้นที่ทำงาน macOS แท้ที่สร้างมาเพื่อความเร็ว',
      'showcase.subtitle': 'สลับแท็บเพื่อดูการใส่แท็กแบบกลุ่ม รายการเทียบเคียง และแกลเลอรีภาพปก HD',
      'showcase.tabWorkspace': 'การทำงานแบบกลุ่ม',
      'showcase.tabInspector': 'รายการที่ตรงกันและส่วนต่าง',
      'showcase.tabCovers': 'แกลเลอรีภาพปก HD',
      'features.title': 'ครบทุกอย่างสำหรับคลังเพลงที่เป็นระเบียบ',
      'features.subtitle': 'พัฒนาด้วย Swift และ SwiftUI ล้วน ไม่มีไลบรารีภายนอก',
      'features.batchTitle': 'ใส่แท็กพร้อมกันได้ 100+ เพลง',
      'features.batchDesc': 'วางโฟลเดอร์เพลงและค้นหาแบบขนานได้สูงสุด 10 เธรด พร้อมแคชภาพปกต่ออัลบั้มเพื่อความรวดเร็ว',
      'features.lookupTitle': 'ค้นหาอัจฉริยะจาก 3 แหล่งข้อมูล',
      'features.lookupDesc': 'จับคู่จาก iTunes / Apple Music, Deezer (BPM และเพลงอิเล็กทรอนิกส์) และ MusicBrainz + Cover Art Archive',
      'features.formatsTitle': 'โคเดก Pure-Swift แบบไม่สูญเสียข้อมูล',
      'features.formatsDesc': 'อ่านและเขียนแท็กตามมาตรฐานด้วย Atomic Write โดยไม่แปลงไฟล์เสียงซ้ำ',
      'features.coverTitle': 'แกลเลอรีภาพปก HD 1000×1000',
      'features.coverDesc': 'เลือกภาพปกความละเอียดสูง ใช้กับทั้งอัลบั้มในคลิกเดียว หรือลากไฟล์ PNG/JPEG ของคุณมาวาง',
      'features.toolsTitle': 'เครื่องมือแบบกลุ่มและมินิเพลเยอร์',
      'features.toolsDesc': 'ดึงแท็กจากชื่อไฟล์ เปลี่ยนชื่อไฟล์จากแท็ก ล้างข้อความขยะ ใส่เลขแทร็กอัตโนมัติ และกด Space เพื่อลองฟัง',
      'features.nativeTitle': 'UI แบบ macOS แท้ — ฟรี โอเพนซอร์ส ไร้การติดตาม',
      'features.nativeDesc': 'สร้างด้วย SwiftUI สำหรับ macOS 14+ ไม่มี Electron ไม่มีบัญชี ไม่มีค่าสมัครสมาชิก บันทึกลงไฟล์เมื่อกด ⌘S เท่านั้น',
      'install.title': 'ติดตั้งอย่างรวดเร็วและคำถามที่พบบ่อย',
      'install.subtitle': 'พร้อมใช้งานบน macOS 14+ ภายในไม่ถึงหนึ่งนาที',
      'install.stepsTitle': 'ติดตั้งบน macOS',
      'install.step1': 'ดาวน์โหลด <code>TagCraft-*-macOS.zip</code> ล่าสุดจาก GitHub Releases แล้วแตกไฟล์',
      'install.step2': 'ลาก <strong>TagCraft.app</strong> ไปยังโฟลเดอร์ <strong>Applications</strong>',
      'install.step3': 'ในการเปิดครั้งแรก คลิกขวา <strong>TagCraft.app → Open</strong> หรือล้างสถานะกักกันใน Terminal:',
      'install.winNote': 'ใช้ Windows อยู่หรือไม่? ตัวติดตั้งและเวอร์ชันพกพา (.zip) สำหรับ Windows 10/11 (x64) ก็มีให้ดาวน์โหลดใน GitHub Releases เช่นกัน',
      'faq.title': 'คำถามที่พบบ่อย',
      'faq.q1': 'TagCraft แปลงไฟล์หรือลดคุณภาพเสียงหรือไม่?',
      'faq.a1': 'ไม่เลย TagCraft แก้ไขเฉพาะคอนเทนเนอร์เมตาดาตา (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) โดยคงข้อมูลเสียงไว้เหมือนเดิมทุกบิต',
      'faq.q2': 'ทำไม macOS จึงแจ้งเตือนผู้พัฒนาที่ไม่รู้จัก?',
      'faq.a2': 'TagCraft เป็นซอฟต์แวร์โอเพนซอร์สฟรีที่ลงชื่อแบบ ad-hoc โดยไม่ได้ใช้ใบรับรอง Apple Developer ID แบบเสียเงิน',
      'faq.q3': 'รองรับไฟล์เสียงรูปแบบใดบ้าง?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis และ Opus',
      'faq.q4': 'ระบบจะบันทึกแท็กลงไฟล์ทันทีระหว่างค้นหาอัตโนมัติหรือไม่?',
      'faq.a4': 'ไม่ ระบบจะแสดงเป็นฉบับร่างและไฮไลต์ฟิลด์ที่เปลี่ยน เพื่อให้ตรวจสอบก่อนกดบันทึก (⌘S)'
    },
    'pt-BR': {
      'nav.features': 'Recursos',
      'nav.install': 'Instalar',
      'hero.platform': 'macOS 14+ · Apple Silicon e Intel',
      'hero.title': 'Busca rápida e edição em lote para mais de 100 faixas.',
      'hero.subtitle': 'Arraste álbuns ou pastas inteiras, encontre tags precisas e capas 1000×1000 em segundos, revise cada campo alterado antes de salvar e grave metadados sem recodificar o áudio.',
      'hero.download': 'Baixar para macOS',
      'hero.adHocBadge': 'Assinatura local (ad-hoc)',
      'hero.adHocHint': 'Se o macOS Gatekeeper avisar na primeira abertura, execute no Terminal:',
      'common.copy': 'Copiar',
      'common.copied': 'Copiado',
      'showcase.title': 'Interface nativa do macOS feita para velocidade',
      'showcase.subtitle': 'Alterne as abas para ver a edição em lote, correspondências e a galeria de capas HD.',
      'showcase.tabWorkspace': 'Edição em lote',
      'showcase.tabInspector': 'Candidatos e diffs',
      'showcase.tabCovers': 'Galeria HD',
      'features.title': 'Tudo o que você precisa para uma biblioteca organizada',
      'features.subtitle': 'Feito em Swift e SwiftUI puros, sem nenhuma dependência de terceiros.',
      'features.batchTitle': 'Edição em lote para mais de 100 faixas de uma vez',
      'features.batchDesc': 'Solte pastas inteiras e faça buscas paralelas (até 10 threads) com cache de capa por álbum.',
      'features.lookupTitle': 'Busca inteligente em três fontes',
      'features.lookupDesc': 'Consulta iTunes / Apple Music, Deezer (BPM e eletrônica) e MusicBrainz + Cover Art Archive com pontuação por duração.',
      'features.formatsTitle': 'Codecs Pure-Swift sem perdas',
      'features.formatsDesc': 'Lê e grava tags no padrão com escrita atômica e zero recodificação do áudio.',
      'features.coverTitle': 'Galeria de capas HD 1000×1000',
      'features.coverDesc': 'Escolha capas em alta resolução, aplique a um álbum inteiro em um clique ou arraste seu próprio PNG/JPEG.',
      'features.toolsTitle': 'Ferramentas em lote e mini player',
      'features.toolsDesc': 'Tags pelo nome do arquivo, renomeação com prévia, limpeza de lixo, numeração automática e prévia com Espaço.',
      'features.nativeTitle': 'UI nativa macOS — grátis, código aberto, zero telemetria',
      'features.nativeDesc': 'SwiftUI puro para macOS 14+. Sem Electron, sem conta, sem assinatura. Nada é gravado até você pressionar ⌘S.',
      'install.title': 'Instalação rápida e FAQ',
      'install.subtitle': 'Pronto no macOS 14+ em menos de um minuto.',
      'install.stepsTitle': 'Instalar no macOS',
      'install.step1': 'Baixe o arquivo <code>TagCraft-*-macOS.zip</code> mais recente no GitHub Releases e extraia.',
      'install.step2': 'Arraste <strong>TagCraft.app</strong> para a pasta <strong>Aplicativos (Applications)</strong>.',
      'install.step3': 'Na primeira abertura, clique com o botão direito em <strong>TagCraft.app → Abrir</strong> ou remova a quarentena no Terminal:',
      'install.winNote': 'Usa Windows? Um instalador nativo e um .zip portátil para Windows 10/11 (x64) também estão disponíveis no GitHub Releases.',
      'faq.title': 'Perguntas frequentes',
      'faq.q1': 'O TagCraft recodifica ou altera meu áudio?',
      'faq.a1': 'Nunca. O TagCraft atualiza apenas os contêineres de metadados (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) com escrita atômica.',
      'faq.q2': 'Por que o macOS mostra aviso de desenvolvedor não identificado?',
      'faq.a2': 'O TagCraft é gratuito e open source, assinado localmente (ad-hoc) sem certificado pago Apple Developer ID.',
      'faq.q3': 'Quais formatos de áudio são compatíveis?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis e Opus.',
      'faq.q4': 'As alterações são gravadas automaticamente no Auto-Tag?',
      'faq.a4': 'Não. O Auto-Tag cria rascunhos destacados e só grava no disco quando você clica em Salvar (⌘S).'
    },
    ko: {
      'nav.features': '기능',
      'nav.install': '설치',
      'hero.platform': 'macOS 14+ · Apple Silicon 및 Intel',
      'hero.title': '100곡 이상 초고속 검색 및 일괄 태깅.',
      'hero.subtitle': '앨범이나 폴더를 끌어다 놓으면 몇 초 만에 정확한 태그와 1000×1000 고화질 커버를 찾습니다. 저장 전 변경 사항을 확인하고 오디오 재인코딩 없이 무손실로 기록하세요.',
      'hero.download': 'macOS용 다운로드',
      'hero.adHocBadge': 'Ad-hoc 서명 빌드',
      'hero.adHocHint': '처음 실행 시 macOS Gatekeeper 경고가 표시되면 터미널에서 실행하세요:',
      'common.copy': '복사',
      'common.copied': '복사됨',
      'showcase.title': '속도에 최적화된 네이티브 macOS 작업 공간',
      'showcase.subtitle': '탭을 전환해 일괄 자동 태깅, 후보 비교, HD 커버 갤러리를 살펴보세요.',
      'showcase.tabWorkspace': '일괄 작업 공간',
      'showcase.tabInspector': '후보 및 변경 사항',
      'showcase.tabCovers': 'HD 커버 갤러리',
      'features.title': '깔끔한 음악 라이브러리를 위한 모든 기능',
      'features.subtitle': '외부 의존성 없이 순수 Swift 및 SwiftUI로 제작되었습니다.',
      'features.batchTitle': '한 번에 100곡 이상 일괄 태깅',
      'features.batchDesc': '폴더 전체를 드롭하고 최대 10개 스레드로 병렬 검색하세요. 앨범 단위 커버 캐싱으로 몇 초 만에 완료됩니다.',
      'features.lookupTitle': '3개 소스 스마트 검색',
      'features.lookupDesc': 'iTunes / Apple Music, Deezer(BPM·일렉트로닉), MusicBrainz + Cover Art Archive를 재생 시간 기반으로 매칭합니다.',
      'features.formatsTitle': '무손실 Pure-Swift 코덱',
      'features.formatsDesc': '오디오 재인코딩 없이 원자적 파일 쓰기로 표준 메타데이터를 안전하게 저장합니다.',
      'features.coverTitle': 'HD 1000×1000 커버 갤러리',
      'features.coverDesc': '고해상도 커버 후보를 탐색해 클릭 한 번으로 앨범 전체에 적용하거나 PNG/JPEG를 직접 드롭하세요.',
      'features.toolsTitle': '일괄 도구 및 미니 플레이어',
      'features.toolsDesc': '파일명에서 태그 추출, 태그로 파일 이름 변경, 불필요한 문구 정리, 자동 번호 매기기 및 스페이스바 미리듣기.',
      'features.nativeTitle': '네이티브 macOS UI — 무료, 오픈 소스, 원격 측정 없음',
      'features.nativeDesc': 'macOS 14+용 순수 SwiftUI. Electron, 계정, 구독 없음. ⌘S를 누르기 전까지 파일은 변경되지 않습니다.',
      'install.title': '빠른 설치 및 FAQ',
      'install.subtitle': 'macOS 14+에서 1분 안에 시작할 수 있습니다.',
      'install.stepsTitle': 'macOS에 설치',
      'install.step1': 'GitHub Releases에서 최신 <code>TagCraft-*-macOS.zip</code>을 다운로드해 압축을 풉니다.',
      'install.step2': '<strong>TagCraft.app</strong>을 <strong>응용 프로그램(Applications)</strong> 폴더로 드래그합니다.',
      'install.step3': '처음 실행 시 <strong>TagCraft.app 우클릭 → 열기</strong>를 누르거나 터미널에서 격리 속성을 해제하세요:',
      'install.winNote': 'Windows를 사용하시나요? Windows 10/11 (x64) 설치 파일과 포터블 .zip도 GitHub Releases에서 제공됩니다.',
      'faq.title': '자주 묻는 질문',
      'faq.q1': '오디오 파일이 다시 인코딩되나요?',
      'faq.a1': '아니요. TagCraft는 원자적 쓰기로 메타데이터 컨테이너(ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO)만 업데이트합니다.',
      'faq.q2': 'macOS에서 확인되지 않은 개발자 경고가 뜨는 이유는 무엇인가요?',
      'faq.a2': '유료 Apple Developer ID 인증서 없이 ad-hoc 서명된 무료 오픈 소스 앱이기 때문입니다.',
      'faq.q3': '어떤 오디오 포맷을 지원하나요?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis, Opus를 지원합니다.',
      'faq.q4': '자동 태그 시 파일이 바로 덮어쓰기 되나요?',
      'faq.a4': '아니요. 변경 사항은 초안으로 강조 표시되며 저장(⌘S)을 누를 때만 디스크에 기록됩니다.'
    },
    it: {
      'nav.features': 'Funzionalità',
      'nav.install': 'Installa',
      'hero.platform': 'macOS 14+ · Apple Silicon e Intel',
      'hero.title': 'Ricerca rapida e tagging in blocco fino a 100+ brani.',
      'hero.subtitle': 'Trascina album o cartelle intere, trova tag precisi e copertine 1000×1000 in pochi secondi, verifica ogni modifica prima di salvare e scrivi metadati senza ricodificare l’audio.',
      'hero.download': 'Scarica per macOS',
      'hero.adHocBadge': 'Build firmata ad-hoc',
      'hero.adHocHint': 'Se macOS Gatekeeper mostra un avviso al primo avvio, esegui nel Terminale:',
      'common.copy': 'Copia',
      'common.copied': 'Copiato',
      'showcase.title': 'Spazio di lavoro nativo macOS progettato per la velocità',
      'showcase.subtitle': 'Cambia vista per esplorare il tagging in blocco, le corrispondenze e la galleria copertine HD.',
      'showcase.tabWorkspace': 'Area di lavoro',
      'showcase.tabInspector': 'Candidati e diff',
      'showcase.tabCovers': 'Galleria HD',
      'features.title': 'Tutto ciò che serve per una libreria musicale impeccabile',
      'features.subtitle': 'Sviluppato in puro Swift e SwiftUI con zero dipendenze esterne.',
      'features.batchTitle': 'Tagging in blocco fino a 100+ brani alla volta',
      'features.batchDesc': 'Trascina intere cartelle e avvia ricerche parallele (fino a 10 thread) con cache delle copertine per album.',
      'features.lookupTitle': 'Ricerca intelligente multi-sorgente',
      'features.lookupDesc': 'Confronta iTunes / Apple Music, Deezer (BPM ed elettronica) e MusicBrainz + Cover Art Archive con punteggio sulla durata.',
      'features.formatsTitle': 'Codec Pure-Swift senza perdite',
      'features.formatsDesc': 'Legge e scrive tag standard con sostituzione atomica dei file e zero ricodifica audio.',
      'features.coverTitle': 'Galleria copertine HD 1000×1000',
      'features.coverDesc': 'Esplora copertine ad alta risoluzione, applicane una a un intero album in un clic o trascina il tuo PNG/JPEG.',
      'features.toolsTitle': 'Strumenti in blocco e mini player',
      'features.toolsDesc': 'Tag dal nome file, rinomina con anteprima, pulizia testo inutile, numerazione automatica e ascolto con Spazio.',
      'features.nativeTitle': 'UI nativa macOS — gratis, open source, zero telemetria',
      'features.nativeDesc': 'SwiftUI puro per macOS 14+. Niente Electron, account o abbonamenti. Ogni modifica è salvata solo con ⌘S.',
      'install.title': 'Installazione rapida e FAQ',
      'install.subtitle': 'Pronto su macOS 14+ in meno di un minuto.',
      'install.stepsTitle': 'Installa su macOS',
      'install.step1': 'Scarica l’ultimo archivio <code>TagCraft-*-macOS.zip</code> da GitHub Releases ed estrailo.',
      'install.step2': 'Trascina <strong>TagCraft.app</strong> nella cartella <strong>Applicazioni</strong>.',
      'install.step3': 'Al primo avvio, clic destro su <strong>TagCraft.app → Apri</strong> oppure rimuovi la quarantena da Terminale:',
      'install.winNote': 'Cerchi Windows? Su GitHub Releases sono disponibili anche l’installer nativo e la versione portatile .zip per Windows 10/11 (x64).',
      'faq.title': 'Domande frequenti',
      'faq.q1': 'TagCraft ricodifica o altera i miei file audio?',
      'faq.a1': 'Mai. TagCraft aggiorna solo i contenitori di metadati (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) con scrittura atomica.',
      'faq.q2': 'Perché macOS mostra un avviso di sviluppatore non identificato?',
      'faq.a2': 'TagCraft è software gratuito open source firmato ad-hoc senza certificato a pagamento Apple Developer ID.',
      'faq.q3': 'Quali formati audio sono supportati?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis e Opus.',
      'faq.q4': 'Le modifiche vengono salvate subito durante l’Auto-Tag?',
      'faq.a4': 'No. L’Auto-Tag prepara bozze evidenziate e scrive su disco solo quando premi Salva (⌘S).'
    },
    pl: {
      'nav.features': 'Funkcje',
      'nav.install': 'Instalacja',
      'hero.platform': 'macOS 14+ · Apple Silicon i Intel',
      'hero.title': 'Szybkie wyszukiwanie i zbiorcze tagowanie ponad 100 utworów.',
      'hero.subtitle': 'Upuść całe albumy lub foldery, automatycznie dopasuj dokładne tagi i okładki 1000×1000 w kilka sekund, sprawdź każdą zmianę przed zapisem i zapisz metadane bez ponownego kodowania audio.',
      'hero.download': 'Pobierz dla macOS',
      'hero.adHocBadge': 'Podpis lokalny (ad-hoc)',
      'hero.adHocHint': 'Jeśli macOS Gatekeeper wyświetli ostrzeżenie przy pierwszym uruchomieniu, wpisz w Terminalu:',
      'common.copy': 'Kopiuj',
      'common.copied': 'Skopiowano',
      'showcase.title': 'Natywny interfejs macOS stworzony z myślą o szybkości',
      'showcase.subtitle': 'Przełączaj zakładki, aby zobaczyć pracę zbiorczą, dopasowania i galerię okładek HD.',
      'showcase.tabWorkspace': 'Praca zbiorcza',
      'showcase.tabInspector': 'Dopasowania i zmiany',
      'showcase.tabCovers': 'Galeria HD',
      'features.title': 'Wszystko, czego potrzebujesz do idealnej biblioteki muzycznej',
      'features.subtitle': 'Napisane w czystym Swift i SwiftUI — zero zewnętrznych zależności.',
      'features.batchTitle': 'Zbiorcze tagowanie ponad 100 utworów naraz',
      'features.batchDesc': 'Upuszczaj całe foldery i uruchamiaj równoległe wyszukiwanie (do 10 wątków) z pamięcią podręczną okładek.',
      'features.lookupTitle': 'Inteligentne wyszukiwanie w 3 źródłach',
      'features.lookupDesc': 'Dopasowanie z iTunes / Apple Music, Deezer (BPM i elektronika) oraz MusicBrainz + Cover Art Archive.',
      'features.formatsTitle': 'Bezstratne kodeki Pure-Swift',
      'features.formatsDesc': 'Odczyt i zapis zgodny ze specyfikacją z atomową podmianą plików i bez rekompresji dźwięku.',
      'features.coverTitle': 'Galeria okładek HD 1000×1000',
      'features.coverDesc': 'Przeglądaj okładki w wysokiej rozdzielczości, zastosuj jedną do całego albumu jednym kliknięciem lub upuść własny PNG/JPEG.',
      'features.toolsTitle': 'Narzędzia zbiorcze i mini odtwarzacz',
      'features.toolsDesc': 'Tagi z nazwy pliku, zmiana nazw plików z podglądem, czyszczenie śmieci, autonumeracja i odsłuch spacją.',
      'features.nativeTitle': 'Natywny macOS UI — darmowy, open source, zero telemetrii',
      'features.nativeDesc': 'Czysty SwiftUI dla macOS 14+. Bez Electrona, kont i subskrypcji. Zmiany zapisywane są dopiero po ⌘S.',
      'install.title': 'Szybka instalacja i FAQ',
      'install.subtitle': 'Gotowe do pracy na macOS 14+ w mniej niż minutę.',
      'install.stepsTitle': 'Instalacja na macOS',
      'install.step1': 'Pobierz najnowsze archiwum <code>TagCraft-*-macOS.zip</code> z GitHub Releases i rozpakuj je.',
      'install.step2': 'Przeciągnij <strong>TagCraft.app</strong> do folderu <strong>Aplikacje (Applications)</strong>.',
      'install.step3': 'Przy pierwszym uruchomieniu kliknij prawym <strong>TagCraft.app → Otwórz</strong> lub usuń kwarantannę w Terminalu:',
      'install.winNote': 'Szukasz wersji na Windows? Natywny instalator oraz wersja przenośna .zip dla Windows 10/11 (x64) są również dostępne w GitHub Releases.',
      'faq.title': 'Częste pytania',
      'faq.q1': 'Czy TagCraft ponownie koduje moje pliki audio?',
      'faq.a1': 'Nigdy. TagCraft aktualizuje wyłącznie kontenery metadanych (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) poprzez zapis atomowy.',
      'faq.q2': 'Dlaczego macOS pokazuje ostrzeżenie o nieznanym deweloperze?',
      'faq.a2': 'TagCraft to darmowe oprogramowanie open source podpisane lokalnie (ad-hoc) bez płatnego certyfikatu Apple Developer ID.',
      'faq.q3': 'Jakie formaty audio są obsługiwane?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis oraz Opus.',
      'faq.q4': 'Czy zmiany zapisują się automatycznie podczas auto-tagowania?',
      'faq.a4': 'Nie. Auto-tagowanie wypełnia wersje robocze i podświetla zmienione pola, dopóki nie klikniesz Zapisz (⌘S).'
    }
  };

  const SUPPORTED_LANGS = Object.keys(translations);
  let currentLang = 'en';

  function normalizeLang(raw) {
    if (!raw) return 'en';
    const lower = raw.toLowerCase();
    if (SUPPORTED_LANGS.includes(raw)) return raw;
    if (lower.startsWith('zh')) return 'zh-Hans';
    if (lower.startsWith('pt')) return 'pt-BR';
    const prefix = lower.split('-')[0];
    if (SUPPORTED_LANGS.includes(prefix)) return prefix;
    return 'en';
  }

  function detectInitialLang() {
    try {
      const saved = localStorage.getItem(STORAGE_KEY);
      if (saved && SUPPORTED_LANGS.includes(saved)) return saved;
    } catch (_) {
      // ignore storage errors
    }
    return normalizeLang(navigator.language || 'en');
  }

  function applyLang(lang) {
    currentLang = SUPPORTED_LANGS.includes(lang) ? lang : 'en';
    document.documentElement.lang = currentLang;
    document.documentElement.dataset.lang = currentLang;

    const dict = translations[currentLang] || translations.en;
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.getAttribute('data-i18n');
      const value = dict[key] || translations.en[key];
      if (value) {
        el.innerHTML = value;
      }
    });

    const selectEl = document.getElementById('lang-select');
    if (selectEl && selectEl.value !== currentLang) {
      selectEl.value = currentLang;
    }

    try {
      localStorage.setItem(STORAGE_KEY, currentLang);
    } catch (_) {
      // ignore storage errors
    }
  }

  function setupTabs() {
    const buttons = document.querySelectorAll('[data-tab]');
    const panels = document.querySelectorAll('[data-panel]');

    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        const target = btn.getAttribute('data-tab');
        buttons.forEach((b) => {
          const active = b === btn;
          b.classList.toggle('is-active', active);
          b.setAttribute('aria-selected', active ? 'true' : 'false');
        });
        panels.forEach((p) => {
          p.classList.toggle('is-active', p.getAttribute('data-panel') === target);
        });
      });
    });
  }

  function setupCopyButtons() {
    document.querySelectorAll('[data-copy-target]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const id = btn.getAttribute('data-copy-target');
        const target = document.getElementById(id);
        if (!target) return;

        const text = target.textContent.trim();
        try {
          await navigator.clipboard.writeText(text);
        } catch (_) {
          const ta = document.createElement('textarea');
          ta.value = text;
          document.body.appendChild(ta);
          ta.select();
          document.execCommand('copy');
          document.body.removeChild(ta);
        }

        const dict = translations[currentLang] || translations.en;
        btn.textContent = dict['common.copied'];
        window.setTimeout(() => {
          btn.textContent = (translations[currentLang] || translations.en)['common.copy'];
        }, 1600);
      });
    });
  }

  async function fetchLatestRelease() {
    const versionEl = document.getElementById('release-version');
    const badgeEl = document.getElementById('release-badge');
    const downloadBtn = document.getElementById('download-btn');
    const downloadMeta = document.getElementById('download-meta');
    const winBtn = document.getElementById('download-win-btn');
    const winMeta = document.getElementById('download-win-meta');
    const winSetupLink = document.getElementById('win-setup-link');
    const winPortableLink = document.getElementById('win-portable-link');

    const fmtMb = (size) => (typeof size === 'number' && size > 0 ? `${(size / (1024 * 1024)).toFixed(1)} MB` : '');

    try {
      const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, {
        headers: { Accept: 'application/vnd.github+json' }
      });
      if (!res.ok) return;
      const data = await res.json();

      if (data.tag_name && versionEl) {
        versionEl.textContent = data.tag_name;
      }
      if (data.html_url && badgeEl) {
        badgeEl.href = data.html_url;
      }

      const assets = Array.isArray(data.assets) ? data.assets : [];
      const macAsset = assets.find((a) =>
        /mac/i.test(a.name || '') && /\.(zip|dmg)$/i.test(a.name || '')
      ) || assets.find((a) => /\.(zip|dmg)$/i.test(a.name || '') && !/portable/i.test(a.name || ''));
      const winSetupAsset = assets.find((a) => /setup\.exe$/i.test(a.name || ''));
      const winPortableAsset = assets.find((a) => /portable\.zip$/i.test(a.name || ''));

      if (macAsset && macAsset.browser_download_url && downloadBtn) {
        downloadBtn.href = macAsset.browser_download_url;
        const sizeText = fmtMb(macAsset.size);
        if (downloadMeta && sizeText) downloadMeta.textContent = sizeText;
      } else if (downloadBtn) {
        downloadBtn.href = FALLBACK_RELEASE_URL;
      }

      if (winSetupAsset && winSetupAsset.browser_download_url) {
        const sizeText = fmtMb(winSetupAsset.size);
        if (winBtn) winBtn.href = winSetupAsset.browser_download_url;
        if (winMeta && sizeText) winMeta.textContent = sizeText;
        if (winSetupLink) {
          winSetupLink.href = winSetupAsset.browser_download_url;
          winSetupLink.textContent = sizeText ? `Installer (.exe · ${sizeText})` : 'Installer (.exe)';
        }
      }

      if (winPortableAsset && winPortableAsset.browser_download_url && winPortableLink) {
        const sizeText = fmtMb(winPortableAsset.size);
        winPortableLink.href = winPortableAsset.browser_download_url;
        winPortableLink.textContent = sizeText ? `Portable (.zip · ${sizeText})` : 'Portable (.zip)';
      }
    } catch (_) {
      if (downloadBtn) downloadBtn.href = FALLBACK_RELEASE_URL;
    }
  }

  document.addEventListener('DOMContentLoaded', () => {
    applyLang(detectInitialLang());

    const selectEl = document.getElementById('lang-select');
    if (selectEl) {
      selectEl.addEventListener('change', (e) => applyLang(e.target.value));
    }

    setupTabs();
    setupCopyButtons();
    fetchLatestRelease();
  });
})();
