# VODKA — оптимизация под Windows 11 · Core Ultra 7 265K · 32 GB RAM · RTX 5060 8 GB

Этот профиль (ветка `opt/265k-rtx5060`, Cargo feature `my-pc`) собран специально под твой домашний ПК и цель **1080p · Series S · максимум FPS и ровный фреймтайм · DLSS Quality / DLAA + DLSS FG 2x/3x**.

---

## Что изменено в коде

### 1. CPU: исправление топологии Arrow Lake (8P + 12E без Hyper-Threading)
У Core Ultra 7 265K нет SMT/HT, поэтому стандартный VODKA видел в P-core пуле `8` логических потоков и включал ограничения для 4–6-ядерных процессоров:
- **Subrender recording workers** (`apps/larp/src/subrender.rs`): на 265K по умолчанию теперь **8 воркеров** (по одному на каждое физическое Lion Cove P-ядро) вместо 6.
- **Снят зажим приоритетов** (`crates/larp-hle/src/modules/placement.rs`): больше не срабатывает 6C/12T-ограничение `LARP_TITLE_PRIORITY_MAX = +1`.
- **Аудио перенесено на Skymont E-ядра** (`crates/larp-hle/src/modules/placement.rs`, `crates/larp-hle/src/modules/apu/workers.rs`): под feature `my-pc` добавлен режим `LARP_AUDIO_CORES=ecores` (дефолт), а пул Opus-воркеров увеличен с **2 до 4**. P-ядра полностью свободны от аудиопотоков.
- **3-фазный `sendprep`** (`crates/larp-gpu/src/host/sendprep.rs`): с учётом всех 20 физических ядер включаются `parts = 3` и `min_weight = 256` для лучшего перекрытия CPU/GPU.
- **Фоновая компиляция пайплайнов на E-ядрах** (`crates/larp-gpu/src/pipeline/make.rs`): in-world лимит поднят с 3 до **6 воркеров** (привязаны строго к 12 E-ядрам).
- **DirectStorage** (`crates/larp-hle/src/modules/dstorage.rs`): все 12 воркеров на 12 E-ядрах получают расширенный staging-буфер **160 MiB** (для 32 GB RAM) и разрешение на буст срочных чтений без прерывания P-ядер.

### 2. RAM 32 GB
- **Удержание графических пайплайнов** (`crates/larp-gpu/src/pipeline/make.rs`): под `my-pc` по умолчанию включён `LARP_KEEP_GRAPHICS_PIPELINES=all` (держит все скомпилированные графические PSO в RAM, пока свободно > 4 GiB — убирает микрофризы при повторном использовании).
- **Расширенный warm-пул арен** (`crates/larp-gpu/src/pager.rs`): потолок `WARM_CAP_KEEP` увеличен с 2 GiB до **4 GiB**, что резко сокращает `VirtualFree(MEM_DECOMMIT)` и кросс-ядерные TLB shootdown по 20 ядрам во время езды по городу.

### 3. GPU: RTX 5060 (8 GB Blackwell) + специализация горячих путей
- Под feature `my-pc` компилятор (Fat LTO) **статически вырезает** в горячих циклах рендеринга, дескрипторов, барьеров и RT все runtime-проверки под Wine/Proton и AMD/RDNA (`on_wine`, `view_age_mode`, `rtas_copy_barrier`, `radeon_descriptor_holds`, `cbv_stride_word`, `before_dispatch`, `tiles_after_copies`, `drop_unbuilt_rt`).
- **Сохранены все защитные механизмы Blackwell и 8 GB VRAM**: отключённая компакция пребилд-RT (`#4149/#4322`), драйверный фикс теней `shadow_od`, 32 MiB компактные текстурные блоки, алиасинг хипов `share_pool`, нативный Streamline DLSS FG 2x–4x без MFG-Unlocker.
- **C++ `D3D12MemAlloc`** (`crates/larp-gpu/build.rs`): компилируется под MSVC с `/O2 /Oi /Ot /arch:AVX2 /DNDEBUG`.
- **Кэш шейдеров не сломан**: `Cargo.toml` в корне, `crates/larp-shader` и `shader_cache.rs` не тронуты — встроенный `shader-manifest` и существующий кэш полностью совместимы.

---

## Как подтягивать новые релизы от разработчика

Ветка `main` остаётся чистой копией апстрима (`origin` = `git.vodka.build/skuza/vodka.git`), а все наши доработки живут на `opt/265k-rtx5060` в изолированных местах (минимум касаний апстрим-файлов).

Когда выйдет новый релиз VODKA (например, `v0.9.2` или `v0.10.0`):

**На Mac:**
```bash
./scripts/sync-upstream.sh            # подтянет последний стабильный тег vX.Y.Z и сделает rebase (с бэкап-веткой)
# или на конкретный тег / main:
./scripts/sync-upstream.sh --tag v0.9.2
./scripts/sync-upstream.sh --main
```

**На Windows 11:**
```powershell
.\scripts\sync-upstream.ps1 -BuildInstaller
```

Скрипт автоматически создаёт страховочную ветку `backup/opt-265k-...` перед `rebase`, так что откатить можно в любой момент.

---

## Сборка установщика `VODKA-5060W-Setup.exe`

Установщик ставит приложение в `%LOCALAPPDATA%\VODKA 5060W` (без прав администратора), создаёт ярлыки **`VODKA 5060W`** на Рабочем столе и в меню «Пуск», регистрирует удаление в Windows и **не трогает** твои сейвы, кэши, моды и скачанные DLSS/Streamline/D3D12 при обновлениях. Встроенный апдейтер в лаунчере заблокирован от перезаписи нашей сборки обычной версией VODKA (кнопка проверки обновлений продолжает работать, чтобы видеть выход новых релизов).

### Вариант А — Сборка `.exe` в облаке через GitHub Actions (прямо с Mac!)
Если выложить этот репозиторий в свой приватный репозиторий на GitHub (например `dizdep/vodka-5060w`):
```bash
git push -u myfork opt/265k-rtx5060
gh workflow run build-vodka-5060w.yml --ref opt/265k-rtx5060 -f create_release=true
```
Через ~12–15 минут GitHub на `windows-2025` соберёт готовый **`VODKA-5060W-Setup.exe`** (Arrow Lake + Fat LTO + `my-pc` + `vodka-5060w` лаунчер + шейдеры + NSIS) — его можно скачать прямо на Mac (`gh run download`) или на Windows и запустить двойным кликом.

### Вариант Б — Локальная сборка на домашнем ПК (Windows 11)

#### 1. Требования
- **Rust 1.98.1** (`rustup` подхватит версию автоматически из `rust-toolchain.toml`) + компонент для PGO:
  ```powershell
  rustup component add llvm-tools
  ```
- **Visual Studio Build Tools 2022** (*Desktop development with C++*) и **Windows 10/11 SDK** (`dxc.exe`).
- **Node.js 24** + **pnpm 11** + **NSIS** (`winget install NSIS.NSIS`).

#### 2. Сборка установщика `VODKA-5060W-Setup.exe`
```powershell
git checkout opt/265k-rtx5060
.\scripts\build-my-pc.ps1 -Installer
```
Готовый установщик появится в **`dist\VODKA-5060W-Setup.exe`** (рядом будет портативный `dist\vodka-5060w-win64.zip`).

#### 3. Максимальная сборка с твоим PGO-профилем + установщик (даёт доп. прирост CPU FPS и 1% Low)
```powershell
# Шаг 1: собрать тренировочный билд (с pgo-flush)
.\scripts\build-my-pc.ps1 -PgoGenerate

# Шаг 2: поиграть 3-5 минут (поездить по центру города, покрутить камерой) через dist\vodka-5060w\vodka.exe
# Затем закрыть игру. В папке pgo-data\ появятся *.profraw файлы.

# Шаг 3: смержить профиль и собрать финальный PGO + Fat LTO + Arrow Lake установщик VODKA-5060W-Setup.exe
.\scripts\build-my-pc.ps1 -PgoUse -Installer
```

---

## Первичная настройка окружения на Windows 11

1. **Скачать только нужные для RTX 5060 рантаймы** (без лишних MFG-Unlocker, FSR и XeSS):
   ```powershell
   cd dist\vodka-my-pc
   .\scripts\get-runtimes.ps1 -Components D3D12,DLSS,Streamline,SDL3
   ```
2. **Один раз прописать NVIDIA-профиль** (от имени Администратора) для увеличенного shader heap:
   ```powershell
   .\vodka.exe nvprofile
   ```
3. **Настройки Windows 11 и NVIDIA**:
   - *Настройки Windows → Система → Дисплей → Графика → Изменение стандартных параметров графики*: **Включить HAGS** (требуется для нативного DLSS Frame Generation).
   - *NVIDIA Control Panel → 3D Settings → Shader Cache Size*: **Unlimited** (или 100 GB).
   - Питание Windows: **Balanced** (на Arrow Lake + Windows 11 Thread Director лучше работает именно на Balanced/Performance, без ручного отключения Core Parking через сторонние твикеры).

---

## Рекомендуемые настройки для 1080p · Series S · RTX 5060 8 GB

### В `settings.ini` (или через GUI-лаунчер `vodka-launcher.exe`)
```ini
upscaler = dlss
upscaler_mode = quality      ; или native (DLAA) — отлично влезает в 8 ГБ на 1080p Series S
frame_generator = dlss
frame_generation = 2x        ; или 3x (под монитор 144–240 Гц)
reflex = on
ray_reconstruction = off
frame_pacing = on
```

Оценка VRAM по встроенной модели VODKA (`vram-model.json`) для RTX 5060 8 GB (доступный DXGI-бюджет ~7200 MiB):
- **1080p Series S + DLSS Quality + FG 2x**: ~`5940 MiB` (запас ~`1.25 GB`, нулевой своп в RAM)
- **1080p Series S + DLSS Quality + FG 3x**: ~`5990 MiB` (запас ~`1.20 GB`)
- **1080p Series S + DLAA + FG 2x**: ~`6240 MiB` (запас ~`0.95 GB`)

### Запуск и предпрогрев шейдеров
```powershell
# Первый запуск — с офлайн-компиляцией всех пайплайнов:
.\dist\vodka-my-pc\scripts\run-my-pc.ps1 -GameExe "D:\Games\Title\game_scarlett_master.exe" -PrepareShaders

# Обычные запуски:
.\dist\vodka-my-pc\scripts\run-my-pc.ps1 -GameExe "D:\Games\Title\game_scarlett_master.exe"
```

---

## Как проверить, что все оптимизации сработали
Открой лог запуска (`LARP_LOG=info`) и проверь строки:
- `recording threads: 8` (8 subrender-воркеров на 8 P-ядрах)
- `dstorage: workers` → `workers = 12, ecores = 12`
- `audio: offloading layer audio workers to background E-cores` и `apu = 4`
- `host pipeline workers: in-world concurrency cap` → `in_world_cap = 6`
- `pipelines: extra graphics retention defaulted to All`
- `send as prepared` → `parts = 3, min_weight = 256`
- В игре нажми **F9** (дважды для полного графика фреймтайма) и проверь отсутствие хитчей (`hitch: frame interval` в логе).
