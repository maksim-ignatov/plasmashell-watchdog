# plasmashell-watchdog

[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![ci](https://github.com/maksim-ignatov/plasmashell-watchdog/actions/workflows/ci.yml/badge.svg)](https://github.com/maksim-ignatov/plasmashell-watchdog/actions/workflows/ci.yml)

Маленький тихий watchdog для пользовательской сессии systemd, который
поднимает зависшую оболочку **KDE Plasma**.

Если панель не реагирует на клики, а `plasmashell` жив, но не отвечает по
D-Bus — watchdog сам перезапустит оболочку.

*Read this in other languages: [English](README.md).*

## Проблема

В KDE Plasma 6.8.x `plasmashell` может уйти в дедлок после ошибки
drag-and-drop в меню Kickoff (`kicker/ItemListView.qml: TypeError: Cannot read
property 'dragActive' of null`) или в менеджере задач
(`taskmanager/main.qml: Don't know how to encode variant of type QMetaType()
as mime type ""`).

Симптомы:

- панель задач не реагирует на клики;
- процесс жив, но `org.kde.plasmashell` не отвечает по D-Bus (`NoReply`),
  из-за чего `spectacle`, `kquitapp6` и другие клиенты зависают;
- `systemctl --user restart plasma-plasmashell.service` «висит» около 90 с:
  зависший шелл игнорирует `SIGTERM`;
- `kquitapp6 plasmashell` висит вечно в ожидании ответа по D-Bus;
- `Restart=on-failure` в systemd не помогает: процесс не завершается.

Ручное спасение из терминала (работает и без этого проекта):

```bash
systemctl --user kill -s SIGKILL plasma-plasmashell.service
# systemd (Restart=on-failure) поднимет новую оболочку через секунду-две
```

## Что делает

Каждые 15 секунд systemd-таймер запускает разовую проверку:

1. пропускает всё, если сессия Plasma не активна (`plasma-workspace.target`);
   сам таймер привязан к этому target, поэтому в GNOME, Sway и других
   окружениях он вообще не работает;
2. опрашивает `org.kde.plasmashell` read-only вызовом D-Bus `Introspect`
   через `busctl` (~5 мс, таймаут 5 с);
3. считает провалы подряд; после **2 подряд** (~20–40 с после зависания) шлёт `SIGKILL`,
   и systemd запускает новую оболочку;
4. если юнит в состоянии `failed` (упал, и systemd сдался), запускает его
   снова;
5. даёт новой оболочке **25 с** на старт и не перезапускает чаще одного раза
   в **60 с**.

Шелл, который вы остановили сами, он не воскрешает: штатно остановленный
(`inactive`) юнит не трогает, как и `plasmashell`, запущенный вне юнита
(`plasmashell --replace`, Plasma без systemd).

Пишет в журнал только когда реально что-то перезапускает.

### Вы узнаете, что он сработал

Уведомления в Plasma показывает сам plasmashell, поэтому watchdog ждёт, пока
новая оболочка ответит, и затем показывает уведомление на рабочем столе:
*«Plasma была перезапущена — Оболочка Plasma зависла и была перезапущена в
15:42 (no D-Bus reply (2 checks in a row))»* (на английском при не-русской
локали). Отправляется по D-Bus через `busctl`, `notify-send` не нужен; если
показать его за 10 минут не удалось, оно отбрасывается. Отключается через
`PLASMASHELL_WATCHDOG_NOTIFY=0`. Полная история остаётся в журнале:

```bash
journalctl --user -t plasmashell-watchdog
```

## Незаметность

- Работает целиком в пользовательской сессии — без root, без демона и без
  дополнительных пакетов. Зависимости: `bash`, `systemd` (`systemctl`,
  `busctl`), `pgrep` (`procps`), `logger`, `flock` (`util-linux`), `timeout`,
  `stat` (`coreutils`).
- Разовый `oneshot`-процесс раз в 15 с, сразу завершается; `flock` не даёт
  проверкам выполняться параллельно.
- Низкий приоритет и лимиты: `Nice=15`, `IOSchedulingClass=idle`,
  `CPUQuota=20%`, `MemoryMax=96M`.
- У каждого внешнего вызова есть таймаут; вся проверка ограничена 90 с.
- `LogLevelMax=warning`: пока всё здорово, журнал молчит.
- Не вмешивается, когда юнит в `activating`/`deactivating`, во время
  обновления пакетов и вне активной сессии Plasma (логин-экран, выход,
  выключение). Обновление определяется по свежему lock-файлу pacman/libalpm
  или по запущенному процессу `pacman`, `dpkg`, `rpm`, `dnf`, `zypper`,
  `emerge`, `xbps-install` или `apk`. Lock-файл старше часа (остался от
  упавшей транзакции) игнорируется, в журнал об этом пишется один раз.
- Ставит drop-in с `TimeoutStopSec=10` **для штатного юнита Plasma
  `plasma-plasmashell.service`**, чтобы ручной
  `systemctl --user restart plasma-plasmashell.service` завершался за ≤10 с,
  а не за ~90 с. Отключается через `./install.sh --no-dropin`.

## Установка

```bash
git clone https://github.com/maksim-ignatov/plasmashell-watchdog.git
cd plasmashell-watchdog
./install.sh
```

Установщик пользовательский (без `sudo`) и копирует:

- `~/.local/bin/plasmashell-watchdog.sh`
- `~/.config/systemd/user/plasmashell-watchdog.{service,timer}`
- `~/.config/systemd/user/plasma-plasmashell.service.d/plasmashell-watchdog.conf`

Затем перезагружает менеджер пользователя, включает и запускает таймер.
`./install.sh --no-dropin` не ставит (и удаляет ранее поставленный) drop-in
с `TimeoutStopSec`.

### Пакеты дистрибутивов

`install.sh --system` раскладывает файлы для пакета и не трогает запущенный
systemd:

```bash
./install.sh --system --prefix /usr --destdir "$pkgdir"   # например, в PKGBUILD
```

Ставит `/usr/bin/plasmashell-watchdog`,
`/usr/lib/systemd/user/plasmashell-watchdog.{service,timer}` (`ExecStart`
указывает на установленный скрипт) и drop-in (если нет `--no-dropin`).
Каждый пользователь затем включает таймер:

```bash
systemctl --user enable --now plasmashell-watchdog.timer
```

Готовый `PKGBUILD` для Arch Linux лежит в
[`packaging/arch/`](packaging/arch/):

```bash
cd packaging/arch && makepkg -si
```

### Удаление

```bash
./install.sh --uninstall
```

## Использование

```bash
# таймер взведён?
systemctl --user list-timers plasmashell-watchdog.timer

# выполнить проверку прямо сейчас (молча, если всё в порядке)
systemctl --user start plasmashell-watchdog.service

# только перезапуски (действия пишутся с уровнем warning)
journalctl --user -u plasmashell-watchdog.service -t plasmashell-watchdog

# результат последнего запуска
systemctl --user show plasmashell-watchdog.service -p Result -p ExecMainExitTimestamp
```

### Тесты

```bash
./tests/run.sh
```

| Набор | Что проверяет | Требования |
|---|---|---|
| `tests/test-files.sh` | статические проверки: systemd-юниты, drop-in, опции установщика, отсутствие `gdbus` в рантайме, расхождение env-переменных в README и скрипте | нет |
| `tests/test-install.sh` | установка во временный `HOME` с замоканным `systemctl`, повторная установка, `--uninstall`, сохранность чужих файлов, `--no-dropin`, раскладка `--system` в `DESTDIR`, `--help`, неверный аргумент, отказ под root | нет |
| `tests/test-watchdog.sh` | здоровая проверка, подсчёт провалов, порог → `SIGKILL` + `reset-failed` + `start`, grace, cooldown, битый файл состояния, неактивная сессия, target Plasma по умолчанию, lock-файлы (свежий, устаревший, старый алиас), процессы пакетных менеджеров, поиск `plasmashell` в `PATH`, `failed`-юнит, лог неудачного старта, уведомление после перезапуска (постановка в очередь, однократная отправка, локализация, повтор, истечение, отключение), шелл вне юнита, `inactive`-юнит (по умолчанию и по опции), `activating`-юнит — с моками `systemctl`/`busctl`/`pgrep`/`logger` | нет |
| `tests/selftest.sh` | реальная интеграция с systemd: находит зависший временный юнит, убивает его, проверяет новый PID, grace-паузу | пользовательская сессия systemd + session D-Bus (иначе skip) |

`tests/run.sh` возвращает ненулевой код при любом провале; пропуск (skip)
провалом не считается.

## Настройка

Значения по умолчанию меняются через systemd drop-in:

```bash
systemctl --user edit plasmashell-watchdog.service
```

```ini
[Service]
Environment=PLASMASHELL_WATCHDOG_THRESHOLD=3
Environment=PLASMASHELL_WATCHDOG_TIMEOUT=5
Environment=PLASMASHELL_WATCHDOG_GRACE=25
Environment=PLASMASHELL_WATCHDOG_COOLDOWN=60
```

| Переменная | По умолчанию | Смысл |
|---|---|---|
| `PLASMASHELL_WATCHDOG_THRESHOLD` | `2` | Провалов подряд до перезапуска |
| `PLASMASHELL_WATCHDOG_TIMEOUT` | `5` | Таймаут D-Bus-проверки, с |
| `PLASMASHELL_WATCHDOG_GRACE` | `25` | Сколько секунд не трогать только что перезапущенный шелл |
| `PLASMASHELL_WATCHDOG_COOLDOWN` | `60` | Минимальный интервал между перезапусками, с |
| `PLASMASHELL_WATCHDOG_UNIT` | `plasma-plasmashell.service` | Какой юнит сторожить |
| `PLASMASHELL_WATCHDOG_DEST` | `org.kde.plasmashell` | Какое D-Bus-имя опрашивать |
| `PLASMASHELL_WATCHDOG_OBJECT_PATH` | `/PlasmaShell` | D-Bus-путь объекта для опроса |
| `PLASMASHELL_WATCHDOG_SESSION_TARGET` | `plasma-workspace.target` | Цель сессии, которая должна быть активна |
| `PLASMASHELL_WATCHDOG_BINARY` | `plasmashell` из `PATH` | Бинарник, который должен существовать |
| `PLASMASHELL_WATCHDOG_RESTART_INACTIVE` | `0` | `1`: запускать и штатно остановленный (`inactive`) юнит |
| `PLASMASHELL_WATCHDOG_NOTIFY` | `1` | `0`: не показывать уведомление после перезапуска |
| `PLASMASHELL_WATCHDOG_PKG_LOCKS` | `/var/lib/pacman/db.lck` | Lock-файлы через пробел; их наличие означает, что идёт обновление |
| `PLASMASHELL_WATCHDOG_PKG_LOCK_MAX_AGE` | `3600` | Игнорировать lock-файлы старше стольких секунд (`0`: никогда) |
| `PLASMASHELL_WATCHDOG_PKG_PROCS` | `pacman dpkg rpm dnf dnf5 zypper emerge xbps-install apk` | Процессы пакетных менеджеров, которых нужно ждать (пусто: никаких) |
| `PLASMASHELL_WATCHDOG_PACMAN_LOCK` | — | Устаревший алиас для `PKG_LOCKS` |
| `PLASMASHELL_WATCHDOG_STATE_DIR` | `$XDG_RUNTIME_DIR/plasmashell-watchdog` | Каталог состояния |
| `PLASMASHELL_WATCHDOG_TAG` | `plasmashell-watchdog` | Тег `logger` |

Интервал проверки задаётся в
`~/.config/systemd/user/plasmashell-watchdog.timer` (`OnUnitActiveSec=15s`).

## Требования

- KDE Plasma 6 с пользовательским systemd (проверено на Plasma 6.8.3 / 6.8.4,
  Wayland, CachyOS/Arch, NVIDIA, systemd 262);
- `bash`, `busctl` (systemd), `pgrep` (procps), `flock`, `logger`
  (util-linux), `timeout`, `stat` (coreutils) — стандартные утилиты;
- `plasmashell` в `PATH` (или задайте `PLASMASHELL_WATCHDOG_BINARY`).

## Область действия

Это обходной путь для бага Plasma, а не его исправление. Watchdog не даёт
зависшей оболочке испортить сессию; сама причина (QML drag-and-drop в меню
Kickoff и менеджере задач) — на стороне KDE. Пока баг не исправлен, отказ от
перетаскивания в лаунчере/панели задач снижает шанс его срабатывания.

Проект не связан с KDE.

## История изменений

См. [CHANGELOG.md](CHANGELOG.md).

## Лицензия

MIT — см. [LICENSE](LICENSE).
