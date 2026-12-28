(() => {
  const REPO = 'amboorg/TagCraft';
  const FALLBACK_RELEASE_URL = `https://github.com/${REPO}/releases/latest`;
  const STORAGE_KEY = 'tagcraft_lang';

  const translations = {
    en: {
      'nav.features': 'Features',
      'nav.install': 'Install',
      'hero.platform': 'macOS 14+ · Apple Silicon & Intel',
      'hero.title': 'Fast lookup & batch tagging for up to 100+ tracks.',
      'hero.subtitle': 'Drop entire albums or folders, automatically match accurate tags and 1000×1000 cover art in seconds, inspect every field diff before saving, and write lossless spec-compliant metadata directly to your files.',
      'hero.download': 'Download for macOS',
      'hero.adHocBadge': 'Ad-hoc signed build',
      'hero.adHocHint': 'If macOS Gatekeeper warns on first launch, run in Terminal:',
      'common.copy': 'Copy',
      'common.copied': 'Copied',
      'showcase.title': 'Native macOS workspace built for speed',
      'showcase.subtitle': 'Switch views to explore batch auto-tagging, field-level diff inspection, and the HD cover art gallery.',
      'showcase.tabWorkspace': 'Batch Workspace',
      'showcase.tabInspector': 'Candidates & Diffs',
      'showcase.tabCovers': 'HD Cover Gallery',
      'features.title': 'Everything you need for a clean music library',
      'features.subtitle': 'Engineered in pure Swift & SwiftUI with zero third-party dependencies.',
      'features.batchTitle': 'Batch tagging for up to 100+ tracks at once',
      'features.batchDesc': 'Drop folders or hundreds of tracks and run parallel lookups (up to 10 concurrent requests). Album artwork is cached per release so whole albums finish in seconds.',
      'features.lookupTitle': 'Smart multi-source lookup',
      'features.lookupDesc': 'Matches across iTunes / Apple Music, Deezer (BPM & electronic catalogs), and MusicBrainz + Cover Art Archive with duration-aware scoring and junk cleanup.',
      'features.formatsTitle': 'Lossless pure-Swift codecs',
      'features.formatsDesc': 'Reads and writes spec-compliant tags with atomic file replacement and zero audio re-encoding.',
      'features.coverTitle': 'HD 1000×1000 Cover Gallery',
      'features.coverDesc': 'Browse high-resolution artwork candidates, apply one cover to an entire album in a click, or drop your own PNG/JPEG image.',
      'features.toolsTitle': 'Batch tools & live preview',
      'features.toolsDesc': 'Parse tags from filenames, rename files from tags with live preview, clean junk brackets, auto-number tracks, and audition with the built-in mini player (Space).',
      'features.nativeTitle': 'Native macOS UI — free, open source, zero telemetry',
      'features.nativeDesc': 'Built with SwiftUI for macOS 14+. No Electron, no accounts, no subscriptions, and no analytics. Every change is staged and highlighted until you press ⌘S.',
      'install.title': 'Quick Install & FAQ',
      'install.subtitle': 'Up and running on macOS 14+ in under a minute.',
      'install.stepsTitle': 'Install on macOS',
      'install.step1': 'Download the latest <code>TagCraft-*-macOS.zip</code> from GitHub Releases and unzip it.',
      'install.step2': 'Drag <strong>TagCraft.app</strong> into your <strong>Applications</strong> folder.',
      'install.step3': 'On first launch, right-click <strong>TagCraft.app → Open</strong>, or clear the quarantine attribute in Terminal:',
      'install.winNote': 'Looking for Windows? A native Windows 10/11 (x64) installer is also available in GitHub Releases.',
      'faq.title': 'Frequently Asked Questions',
      'faq.q1': 'Does TagCraft re-encode or alter my audio streams?',
      'faq.a1': 'Never. TagCraft only updates metadata containers (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) using atomic file writes, keeping your audio data bit-for-bit intact.',
      'faq.q2': 'Why does macOS show an unidentified developer warning?',
      'faq.a2': 'TagCraft is free, open-source software signed ad-hoc without a paid Apple Developer ID certificate. You can inspect the source code, build it yourself with Xcode, or clear quarantine with the xattr command.',
      'faq.q3': 'Which audio formats are supported?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis, and Opus — all handled by native pure-Swift codecs.',
      'faq.q4': 'Are changes written automatically during auto-tag?',
      'faq.a4': 'No. Auto-tag only fills staged drafts and highlights modified fields so you can review candidates or edit tags before pressing Save (⌘S).'
    },
    ru: {
      'nav.features': 'Возможности',
      'nav.install': 'Установка',
      'hero.platform': 'macOS 14+ · Apple Silicon и Intel',
      'hero.title': 'Быстрый поиск и пакетное тегирование до 100+ треков.',
      'hero.subtitle': 'Перетащите альбомы или папки, автоматически подберите точные теги и обложки 1000×1000 за секунды, проверьте каждое изменение перед сохранением и запишите метаданные без перекодирования аудио.',
      'hero.download': 'Скачать для macOS',
      'hero.adHocBadge': 'Локальная подпись (ad-hoc)',
      'hero.adHocHint': 'Если macOS Gatekeeper предупреждает при первом запуске, выполните в Терминале:',
      'common.copy': 'Копировать',
      'common.copied': 'Скопировано',
      'showcase.title': 'Нативный интерфейс macOS, созданный для скорости',
      'showcase.subtitle': 'Переключайте вкладки, чтобы посмотреть пакетный режим, сравнение кандидатов и галерею HD-обложек.',
      'showcase.tabWorkspace': 'Пакетная работа',
      'showcase.tabInspector': 'Кандидаты и диффы',
      'showcase.tabCovers': 'Галерея HD-обложек',
      'features.title': 'Всё для идеального порядка в медиатеке',
      'features.subtitle': 'Написано на чистом Swift и SwiftUI без единой сторонней зависимости.',
      'features.batchTitle': 'Пакетная обработка до 100+ треков за раз',
      'features.batchDesc': 'Добавляйте целые папки и запускайте параллельный поиск (до 10 потоков). Обложки кэшируются на весь альбом, поэтому обработка занимает секунды.',
      'features.lookupTitle': 'Умный поиск по трём базам',
      'features.lookupDesc': 'Поиск по iTunes / Apple Music, Deezer (BPM и электронная музыка) и MusicBrainz + Cover Art Archive с учётом длительности и очисткой мусора.',
      'features.formatsTitle': 'Нативные кодеки без потерь',
      'features.formatsDesc': 'Чтение и запись строго по спецификациям с атомарной заменой файлов и без перекодирования аудиопотока.',
      'features.coverTitle': 'Галерея HD-обложек 1000×1000',
      'features.coverDesc': 'Выбирайте лучшие обложки высокого разрешения, применяйте на весь альбом в один клик или перетаскивайте свои PNG/JPEG.',
      'features.toolsTitle': 'Пакетные инструменты и мини-плеер',
      'features.toolsDesc': 'Теги из имени файла по шаблону, переименование файлов из тегов с превью, очистка мусора, автонумерация и прослушивание по Space.',
      'features.nativeTitle': 'Нативный macOS UI — бесплатно, открыто, без телеметрии',
      'features.nativeDesc': 'Чистый SwiftUI для macOS 14+. Без Electron, аккаунтов, подписок и аналитики. Все изменения подсвечиваются и записываются только по ⌘S.',
      'install.title': 'Быстрая установка и FAQ',
      'install.subtitle': 'Готово к работе на macOS 14+ меньше чем за минуту.',
      'install.stepsTitle': 'Установка на macOS',
      'install.step1': 'Скачайте последний архив <code>TagCraft-*-macOS.zip</code> из GitHub Releases и распакуйте его.',
      'install.step2': 'Перетащите <strong>TagCraft.app</strong> в папку <strong>Программы (Applications)</strong>.',
      'install.step3': 'При первом запуске нажмите правой кнопкой <strong>TagCraft.app → Открыть</strong> или снимите карантин в Терминале:',
      'install.winNote': 'Нужна версия для Windows? Установщик Windows 10/11 (x64) также доступен в GitHub Releases.',
      'faq.title': 'Частые вопросы',
      'faq.q1': 'Перекодирует ли TagCraft мои аудиофайлы?',
      'faq.a1': 'Никогда. TagCraft обновляет только контейнеры метаданных (ID3v2, Vorbis Comments, MP4 ilst, RIFF INFO) с атомарной записью — аудиопоток остаётся бит-в-бит неизменным.',
      'faq.q2': 'Почему macOS предупреждает о неизвестном разработчике?',
      'faq.a2': 'TagCraft — бесплатное приложение с открытым исходным кодом и ad-hoc подписью без платного сертификата Apple Developer ID. Вы можете проверить код, собрать его в Xcode или снять карантин командой xattr.',
      'faq.q3': 'Какие аудиоформаты поддерживаются?',
      'faq.a3': 'MP3, FLAC, M4A / MP4 / ALAC, WAV, AIFF, OGG Vorbis и Opus — все реализованы нативными pure-Swift кодеками.',
      'faq.q4': 'Записываются ли теги сразу при автопоиске?',
      'faq.a4': 'Нет. Автопоиск заполняет черновики и подсвечивает изменённые поля — на диск изменения попадают только после нажатия «Сохранить» (⌘S).'
    }
  };

  let currentLang = 'en';

  function detectInitialLang() {
    try {
      const saved = localStorage.getItem(STORAGE_KEY);
      if (saved === 'en' || saved === 'ru') return saved;
    } catch (_) {
      // ignore storage errors
    }
    const navLang = (navigator.language || '').toLowerCase();
    return navLang.startsWith('ru') ? 'ru' : 'en';
  }

  function applyLang(lang) {
    currentLang = lang === 'ru' ? 'ru' : 'en';
    document.documentElement.lang = currentLang;
    document.documentElement.dataset.lang = currentLang;

    const dict = translations[currentLang];
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.getAttribute('data-i18n');
      if (dict[key]) {
        el.innerHTML = dict[key];
      }
    });

    document.querySelectorAll('[data-set-lang]').forEach((btn) => {
      btn.classList.toggle('is-active', btn.getAttribute('data-set-lang') === currentLang);
    });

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

        const dict = translations[currentLang];
        btn.textContent = dict['common.copied'];
        window.setTimeout(() => {
          btn.textContent = translations[currentLang]['common.copy'];
        }, 1600);
      });
    });
  }

  async function fetchLatestRelease() {
    const versionEl = document.getElementById('release-version');
    const badgeEl = document.getElementById('release-badge');
    const downloadBtn = document.getElementById('download-btn');
    const downloadMeta = document.getElementById('download-meta');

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
      ) || assets.find((a) => /\.(zip|dmg)$/i.test(a.name || ''));

      if (macAsset && macAsset.browser_download_url && downloadBtn) {
        downloadBtn.href = macAsset.browser_download_url;
        if (downloadMeta && typeof macAsset.size === 'number' && macAsset.size > 0) {
          const mb = (macAsset.size / (1024 * 1024)).toFixed(1);
          downloadMeta.textContent = `${mb} MB`;
        }
      } else if (downloadBtn) {
        downloadBtn.href = FALLBACK_RELEASE_URL;
      }
    } catch (_) {
      if (downloadBtn) downloadBtn.href = FALLBACK_RELEASE_URL;
    }
  }

  document.addEventListener('DOMContentLoaded', () => {
    applyLang(detectInitialLang());

    document.querySelectorAll('[data-set-lang]').forEach((btn) => {
      btn.addEventListener('click', () => applyLang(btn.getAttribute('data-set-lang')));
    });

    setupTabs();
    setupCopyButtons();
    fetchLatestRelease();
  });
})();
