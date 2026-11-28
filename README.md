# install.sh

Bootstrap-скрипт для установки базового набора админских утилит на удалённые
машины. Доставка — через `curl`, установка — через `apt` плюс официальные
установщики для инструментов, которых нет в репозиториях.

Один файл, без внешних зависимостей кроме `apt` и coreutils.

## Поддерживаемые системы

Официально поддерживаются **только**:

| Система | Как определяется |
| -------- | ---------------- |
| Proxmox VE | наличие `/etc/pve/version` или команды `pveversion` |
| Debian 13 (trixie) | `/etc/os-release`: `ID=debian`, `VERSION_ID=13` |

На любой другой системе скрипт завершается с кодом `3` и не меняет ничего:

```
[install.sh] Unsupported host: Ubuntu 24.04. Supported systems: Proxmox VE, Debian 13
```

Требования к самой машине: Linux, архитектура `amd64`, `apt` (Debian/Ubuntu),
root или `sudo`.

## Быстрый старт

```bash
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash
```

Скрипт:

1. определяет систему и отказывается работать на неподдерживаемой;
2. показывает чек-лист и ждёт выбора;
3. обновляет индекс пакетов (`apt-get update`);
4. пропускает уже установленные пакеты;
5. ставит выбранное: apt-пакеты одним вызовом `apt-get install`, extras — их
   собственными установщиками в домашний каталог пользователя;
6. проверяет результат и выводит сводку.

Повторный запуск безопасен: уже установленное не переустанавливается.

## Интерактивный выбор

Без аргументов и без `--yes` скрипт показывает чек-лист и ставит **только то,
что отмечено**. По умолчанию **не отмечено ничего** — отметьте нужное
пробелом, `ENTER` подтверждает выбор:

```
┌ install.sh ─────────────────────────────────────────────────────────┐
│ Select the packages to install (SPACE toggles, ENTER confirms)      │
│                                                                        │
│  [ ] jq               (apt)     [ ] zsh             (apt)             │
│  [ ] curl             (apt)     [ ] oh-my-zsh       (extra)           │
│  ...                                                                  │
│      [ ] nvm           (extra)   [ ] deno           (extra)           │
└────────────────────────────────────────────────────────────────────────┘
```

Управление: `SPACE` — переключить, стрелки — перемещение, `ENTER` — подтвердить,
`ESC` — отменить (ничего не ставится). Если ничего не отмечено и нажать
`ENTER`, скрипт ничего не устанавливает и выходит с кодом `0`.

Меню рисуется через `whiptail`, он доставляется скриптом
(`apt-get install whiptail`) перед показом меню. Выбранные пункты читаются
через `--output-fd`: интерфейс рисуется в терминал, а список отмеченных
пунктов пишется скрипту в отдельный файловый дескриптор.

Если `whiptail` поставить не удалось или терминал непригоден для TUI,
выводится текстовый список с номерами:

```
   1) jq (apt)
   2) curl (apt)
   ...
Enter numbers or ranges (e.g. 1,3-5,18), Enter = none, q = quit: 1,3-5
```

Если терминала нет вовсе (CI, Ansible, cron), меню не показывается и
устанавливается весь набор по умолчанию.

## Индикация выполнения

Долгие шаги показываются спиннером с коротким описанием и таймером:

```
[install.sh] Detected system: Proxmox VE 9.2.2
| Refreshing the apt package index (12s)
| Installing the packages (43s)
| Installing oh-my-zsh for root (4s)
| Installing Node.js LTS for root (28s)
| Downloading the VS Code Server 1.148.0 (95s)
```

Если терминала нет (CI, вывод в файл), вместо спиннера печатаются обычные
строки с тем же текстом.

## Набор по умолчанию

| Пакет        | Назначение                        |
| ------------ | --------------------------------- |
| `jq`         | работа с JSON                     |
| `wget`       | загрузка файлов                   |
| `git`        | система контроля версий           |
| `vim`        | редактор                           |
| `neovim`     | neovim (LazyVim ставится сверху)   |
| `htop`       | монитор процессов                 |
| `tmux`       | терминальный мультиплексор        |
| `unzip`      | распаковка zip-архивов            |
| `zip`        | упаковка в zip-архивы              |
| `net-tools`  | `ifconfig`, `netstat` и т.п.       |
| `dnsutils`   | `dig`, `nslookup`                  |
| `traceroute` | диагностика маршрутов             |
| `ncdu`       | анализ занимаемого диска          |
| `zsh`        | shell (нужен для oh-my-zsh)        |
| `ca-certificates` | корневые сертификаты HTTPS    |
| `libatomic1`, `libstdc++6` | runtime-библиотеки для node / VS Code Server |

## Extras

Эти инструменты ставятся не из `apt`, а их собственными установщиками, **в
домашний каталог пользователя** (не в `/root`): если скрипт запущен через
`sudo`, берётся пользователь из `SUDO_USER`.

| Extra | Что ставится | Куда |
| ----- | ------------ | ---- |
| `oh-my-zsh` | [ohmyz.sh](https://ohmyz.sh/) | `~/.oh-my-zsh`, шаблон `~/.zshrc` (старый `~/.zshrc` сохраняется как `~/.zshrc.pre-oh-my-zsh`) |
| `nvm` | [nvm](https://github.com/nvm-sh/nvm) | `~/.nvm` + блок в rc-файл login-шелла |
| `node-lts` | Node.js LTS через nvm | `~/.nvm/versions/node/*`, alias `default` → `lts/*` |
| `lazynvim` | [LazyVim](https://www.lazyvim.org/) — конфиг neovim | `~/.config/nvim` (starter-репозиторий) |
| `deno` | [deno](https://deno.com/) | `~/.deno` |
| `opencode` | [opencode](https://opencode.ai/) | `~/.opencode/bin` |
| `vscode-server` | VS Code Server для Remote-SSH | `~/.vscode-server/bin/<commit>/` |

Порядок важен: `oh-my-zsh` создаёт `~/.zshrc`, и уже после этого `nvm` дописывает
в него свой блок.

`vscode-server` качается с официального API Microsoft, архив сверяется по
SHA-256 из ответа API и раскладывается в `~/.vscode-server/bin/<commit>/` —
это тот же путь, который проверяет расширение Remote-SSH. Если версия
установленного на клиенте VS Code отличается, расширение докачает свою
сборку сервера.

Все extras ставят единицы `PATH` в rc-файлы пользователя (`~/.zshrc`,
`~/.bashrc`, `~/.profile`), чтобы инструменты были доступны и в zsh, и в bash.

## Примеры

```bash
# список пакетов по умолчанию
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --list

# показать план установки, ничего не меняя
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --dry-run

# без меню, весь набор по умолчанию
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --yes

# конкретные tools: пакеты и extras (ставится ровно то, что перечислено)
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- neovim lazynvim deno

# набор по умолчанию + дополнительные пакеты
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --defaults nginx redis-server

# только часть extras
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --extras oh-my-zsh,node-lts

# без extras (быстрее, ничего не качается в home)
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --no-extras

# не менять shell по умолчанию (по умолчанию ставится zsh)
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --no-chsh

# полный вывод apt-get
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash -s -- --verbose
```

Аргументы после `-s --` обязательны, если нужны параметры: `bash` без `-s --`
их не передаст.

Скрипт можно сохранить локально и запускать как обычный файл:

```bash
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh -o install.sh
chmod +x install.sh
sudo ./install.sh --defaults nginx
```

## Опции

| Опция           | Описание                                                |
| --------------- | ------------------------------------------------------- |
| `-h`, `--help`  | справка                                                  |
| `--list`        | напечатать набор по умолчанию (по одному имени в строке) |
| `-n`, `--dry-run`| показать план установки, ничего не менять               |
| `--skip-update` | не выполнять `apt-get update`                            |
| `--defaults`    | ставить набор по умолчанию **плюс** указанные пакеты     |
| `-v`, `--verbose`| показывать полный вывод `apt-get`                        |
| `-y`, `--yes`   | без меню, ставить весь набор по умолчанию                |
| `--no-extras`   | не ставить extras (oh-my-zsh, nvm, node-lts, lazynvim, deno, opencode, vscode-server) |
| `--extras LIST` | ставить только указанные extras, через запятую            |
| `--no-chsh`     | не менять shell по умолчанию (по умолчанию ставится `zsh`) |

Меню показывается, только если пользователь ничего не указал явно: нет
позиционных пакетов, нет `--extras`, нет `--yes`. Позиционные аргументы —
это **tools**, которые нужно поставить: имя пакета (`jq`, `neovim`) или имя
extra (`oh-my-zsh`, `nvm`, `node-lts`, `lazynvim`, `deno`, `opencode`,
`vscode-server`). Ставится ровно то, что перечислено; `--defaults` добавляет
весь набор по умолчанию. Повторы автоматически удаляются.

Extras ставятся всегда (кроме `--no-extras`), независимо от списка apt-пакетов.
`--extras` ограничивает их состав.

После установки `zsh` становится shell по умолчанию для того пользователя,
от имени которого запущен скрипт (`chsh`), а сам `zsh` добавляется в
`/etc/shells`. Отключается флагом `--no-chsh`.

Учтите: шелл выбирается **при открытии сессии**, поэтому уже открытые SSH-сессии
остаются на старом шелле — нужен перевход. Терминальные менеджеры (tmux, zellij,
herdr и подобные) запускают панели по своему конфигу: одни берут `$SHELL`
пользователя, другие — зашитый путь. Для herdr это лечится строкой в
`~/.config/herdr/config.toml`:

```toml
[terminal]
default_shell = "/usr/bin/zsh"
```

и перезагрузкой `herdr server reload-config`.

Отдельно про `ControlMaster` в `~/.ssh/config`: если включено мультиплексирование,
sshd держит запись `passwd` в priv-процессе мастер-соединения — и все сессии
поверх него получают шелл, записанный **на момент создания мастера**. После
`chsh` нужно пересоздать мастер:

```bash
ssh -O exit homelab   # закрыть мастер
ssh homelab           # следующий вход уже с новым шеллом
```

## Коды возврата

| Код | Значение                                          |
| --- | ------------------------------------------------- |
| `0` | успех (или нечего было ставить)                   |
| `1` | ошибка выполнения, пакет не установился или недоступен |
| `2` | ошибка в аргументах                               |
| `3` | неподдерживаемая система или архитектура          |

## Свой список пакетов

Отредактируйте массив `DEFAULT_PACKAGES` в начале `install.sh`:

```bash
DEFAULT_PACKAGES=(
  jq
  curl
  git
  htop
)
```

Скрипт ставит обычные пакеты Debian/Ubuntu, поэтому имена нужно указывать
именно в том виде, в каком они лежат в репозитории (например, `fd-find`,
`dnsutils`, `net-tools`).

Список extras — в массиве `DEFAULT_EXTRAS` рядом:

```bash
DEFAULT_EXTRAS=(
  oh-my-zsh
  nvm
  node-lts
  deno
  opencode
  vscode-server
)
```

## Как это устроено

- Никаких временных файлов и внешних скриптов: только `apt-get`, `apt-cache`,
  `dpkg-query`.
- Скрипт сначала определяет систему (Proxmox VE / Debian 13) и на неподдерживаемой
  завершается до того, как что-либо изменит. `/etc/os-release` читается без
  `source`, чтобы не затереть переменные окружения.
- Меню выбора рисуется через `whiptail`: интерфейс уходит в stdout (терминал),
  а выбранные пункты — в отдельный файловый дескриптор (`--output-fd 3`), иначе
  перехват stdout уводил бы меню в файл, а пользователь видел бы пустой экран.
- Долгие шаги (обновление индекса, установка пакетов, установщики extras)
  идут под спиннером с описанием и таймером; вывод `apt-get` при этом
  скрывается и печатается только при ошибке.
- Все вызовы `apt` идут с `DEBIAN_FRONTEND=noninteractive` и `</dev/null`, чтобы
  при `curl | bash` пакетный менеджер не съел остаток скрипта из stdin.
- `apt-get` запускается с `-o DPkg::Lock::Timeout=120` и
  `-o Acquire::Retries=3` — не падает из-за блокировки от `unattended-upgrades`
  и переживает временные ошибки сети.
- Если общий `apt-get update` падает (например, enterprise-репозиторий требует
  подписку и отдаёт `401`), скрипт повторяет обновление **по каждому
  репозиторию отдельно**, пропускает недоступные и продолжает установку.
  Пропущенные репозитории и причина — в логе и в сводке (`skipped repos`).
- Установка выполняется одним вызовом `apt-get install -y --no-install-recommends`.
- Пакет, которого нет в репозитории, не срывает остальные: он попадает в
  раздел `unavailable` в сводке, а скрипт завершается с кодом `1`.
- Если скрипт запущен из файла от не-root пользователя, он перезапускает себя
  через `sudo`. При запуске через pipe (`curl | bash`) нужен `sudo` в команде.
- Extras выполняются от имени пользователя, который вызвал скрипт: берётся
  `SUDO_USER`, иначе текущий пользователь. `HOME` и `SHELL` подставляются
  явно, чтобы установщики правильно правили rc-файлы.
- oh-my-zsh запускается с `--unattended`: смена шелла не выполняется, старый
  `~/.zshrc` сохраняется как `~/.zshrc.pre-oh-my-zsh`.
- VS Code Server качается через официальный API Microsoft, SHA-256 архива
  сверяется с ответом API, распаковка — в `~/.vscode-server/bin/<commit>/`.

## Безопасность

`curl | bash` выполняет код прямо из сети. Для продакшена:

- зафиксируйте версию скрипта по тегу или коммиту вместо ветки `trunk`;
- скачайте файл, просмотрите его и сверьте SHA256 перед запуском:

```bash
curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh -o install.sh
sha256sum install.sh
less install.sh
sudo bash install.sh
```

## Отладка

- `--dry-run` — посмотреть, что именно будет поставлено;
- `--verbose` — увидеть полный вывод `apt-get` и установщиков;
- повторный запуск не трогает уже установленные пакеты и extras;
- если `apt-get update` падает (например, из-за недоступного зеркала), запустите
  скрипт с `--skip-update`, чтобы использовать имеющийся индекс;
- `node` после установки виден в интерактивных и login-шеллах; для
  неинтерактивных `ssh host 'node -v'` нужен `bash -l` либо ручной `PATH`.

### Не сработало

| Симптом | Причина и решение |
| ------- | ----------------- |
| `Unsupported host: ...` | система не Proxmox VE и не Debian 13 — поддерживаются только они |
| `node: error while loading shared libraries: libatomic.so.1` | не хватает `libatomic1` — он в наборе по умолчанию, поставьте пакет вручную: `apt-get install -y libatomic1` |
| `opencode` / `deno` не найдены | PATH добавляется в rc-файлы; откройте новый терминал или `source ~/.zshrc` |
| `nvm` не найден | nvm подключается в rc-файле login-шелла; `source ~/.bashrc` |
| extras поставились в чужой home | экстрас ставятся от имени `SUDO_USER`; запустите `sudo -u <user> -H bash install.sh` |
| `VS Code Server` не используется клиентом | расширение Remote-SSH ставит сервер своей версии, если она отличается от установленной |
| меню не открылось | `whiptail`/`dialog` не ставятся и терминал без размера — будет текстовый список с номерами |

### Enterprise-репозитории (401 Unauthorized)

Типичная ситуация на Proxmox VE: репозитории `enterprise.proxmox.com` требуют
подписку и возвращают `401`, из-за чего общий `apt-get update` завершается с
ошибкой, хотя обычные репозитории Debian/Ubuntu в порядке.

Скрипт в этом случае:

1. видит, что общий `apt-get update` не прошёл;
2. обновляет репозитории по одному, каждый в изолированном окружении
   (`APT::Get::List-Cleanup=0` не даёт apt удалить индексы остальных);
3. пропускает недоступные и продолжает установку из доступных.

В логе это выглядит так:

```
[install.sh] apt-get update failed, retrying per repository
[install.sh] Package index refreshed for the reachable repositories
[install.sh] Skipped repositories (usually unreachable or need a subscription):
    001-pve-enterprise.list - E: Failed to fetch .../InRelease  401  Unauthorized
```

Если нужен пакет именно из пропущенного репозитория — настройте подписку или
зеркало, либо установите этот пакет отдельно, добавив нужный репозиторий в
`/etc/apt/sources.list.d/` и обновив индекс вручную:

```bash
apt-get update
apt-get install -y proxmox-ve
```
