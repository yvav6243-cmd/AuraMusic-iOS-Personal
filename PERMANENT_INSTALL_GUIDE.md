# Надёжная установка AuraMusic на iPhone без переустановки каждые 7 дней (Windows, без Mac)

## Почему появлялась ошибка «Профиль приложения больше не доступен»

При установке через **Sideloadly / AltStore** с бесплатным Apple ID Apple криптографически ограничивает срок действия сертификата и Provisioning Profile ровно **7 днями**. После истечения 7 дней iOS блокирует запуск приложения. Это системная проверка самой iOS, и убрать её кодом приложения невозможно.

## Сравнение легальных способов

| Способ | Стоимость | Срок действия | Нужен ПК после настройки? | Обновления по воздуху (OTA)? | Проверка Apple App Review? |
|---|---|---|---|---|---|
| Бесплатный Apple ID + Sideloadly | $0 | **7 дней** | Да, каждые 7 дней | Нет | Нет |
| Бесплатный Apple ID + SideStore | $0 | **7 дней** | Только 1 раз *(дальше авто/ручное обновление по Wi-Fi через локальный VPN)* | Ограниченно | Нет |
| **Apple Developer — Ad Hoc + HTTPS OTA** *(Рекомендуется)* | **$99 / год** | **1 год (365 дней)** | **Нет** | **Да** (1 тап в Safari) | **Нет** |
| **Apple Developer — TestFlight (Internal)** | **$99 / год** | **90 дней на сборку** (продлевается при новой сборке) | **Нет** | **Да** (автообновление в TestFlight) | **Нет** *(для Internal; есть авто-проверка ITMS)* |
| App Store (публичный / Unlisted) | $99 / год | Бессрочно (пока активна подписка) | Нет | Да | **Да** *(может отклонить по п. 5.2.3)* |

> **Почему мы рекомендуем Ad Hoc + OTA:**
> - Работает **целый год** без переподписи (обновление сертификата и профиля — всего **1 раз в год**).
> - Не требует прохождения ручного Apple App Review.
> - Работает после любых перезагрузок iPhone, без ПК, без VPN и без Wi-Fi-серверов.
> - `.ipa` криптографически привязан только к **UDID твоего iPhone** — посторонние не смогут его установить.
> - **Никогда не покупайте** дешёвые «сертификаты за $5–15» — это перепроданные корпоративные сертификаты, которые Apple регулярно отзывает вместе с потерей доступа к данным.

---

## Пошаговая настройка (1 раз, ~15 минут, полностью на Windows)

### Шаг 1. Оформить Apple Developer Program ($99/год)
- Удобнее всего: установи на iPhone официальное приложение **Apple Developer** из App Store → вкладка **Account** → **Enroll Now** (или на ПК на [developer.apple.com/programs](https://developer.apple.com/programs/)).
- После подтверждения запиши свой 10-символьный **Team ID** (раздел **Membership details**).

### Шаг 2. Создать постоянный Bundle ID (Identifier)
1. Открой [developer.apple.com/account/resources/identifiers/add/bundleId](https://developer.apple.com/account/resources/identifiers/add/bundleId).
2. Выбери **App IDs** → **App**.
3. Введи описание `AuraMusic` и **Explicit Bundle ID**, например: `com.tvoyeimya.auramusic`.
   - **Критически важно:** запомни этот Bundle ID и **никогда больше не меняй его**. Пока совпадают `Team ID` + `Bundle ID`, iOS при каждом обновлении гарантированно сохраняет все плейлисты, настройки, тексты, обложки и скачанные треки.
4. Нажми **Continue** → **Register**.

### Шаг 3. Зарегистрировать UDID твоего iPhone (для Ad Hoc)
1. Подключи iPhone к Windows и открой **Apple Devices** / **iTunes** (или **Sideloadly** — он сразу показывает UDID).
2. В iTunes/Apple Devices кликни по строке с серийным номером, пока не появится **UDID**, и скопируй его.
3. Открой [developer.apple.com/account/resources/devices/add](https://developer.apple.com/account/resources/devices/add), выбери **iOS, tvOS, watchOS**, введи имя `My iPhone` и вставь **UDID** → **Register**.

### Шаг 4. Создать сертификат Apple Distribution (.p12) на Windows
Запусти в PowerShell из папки проекта:
```powershell
.\scripts\Create-Apple-Distribution-Cert.ps1
```
Скрипт сам:
- создаст приватный ключ и `AuraMusic.certSigningRequest`;
- подскажет ссылку, куда загрузить CSR (`Apple Distribution`) и скачать `distribution.cer`;
- соберёт macOS-совместимый `.p12` (с флагом `-legacy` для OpenSSL 3.x);
- сохранит Base64-файлы в папку `signing-output/` (она уже в `.gitignore`).

### Шаг 5. Создать Ad Hoc Provisioning Profile
1. Открой [developer.apple.com/account/resources/profiles/add](https://developer.apple.com/account/resources/profiles/add).
2. Выбери **Distribution → Ad Hoc** → **Continue**.
3. Выбери свой App ID (`com.tvoyeimya.auramusic`) → **Continue**.
4. Выбери созданный сертификат **Apple Distribution** → **Continue**.
5. Отметь свой **iPhone** → **Continue**.
6. Назови профиль `AuraMusic AdHoc`, нажми **Generate** и скачай `.mobileprovision`.
7. Закодируй его в Base64 в PowerShell:
   ```powershell
   [Convert]::ToBase64String([IO.File]::ReadAllBytes("путь\к\AuraMusic_AdHoc.mobileprovision")) | Set-Clipboard
   ```

### Шаг 6. Добавить секреты в GitHub
Открой в GitHub свой репозиторий → **Settings → Secrets and variables → Actions**:

**Вкладка Secrets (New repository secret):**
- `APPLE_TEAM_ID` — твой 10-символьный Team ID
- `APPLE_DIST_CERT_P12_BASE64` — содержимое `signing-output\APPLE_DIST_CERT_P12_BASE64.base64.txt`
- `APPLE_DIST_CERT_PASSWORD` — пароль, который ты задал для `.p12`
- `APPLE_ADHOC_PROFILE_BASE64` — Base64 от `.mobileprovision`

**Вкладка Variables (New repository variable):**
- `IOS_BUNDLE_IDENTIFIER` — твой точный Bundle ID (например `com.tvoyeimya.auramusic`)
- `ENABLE_GITHUB_PAGES_OTA` — значение `true` *(включает 1-тап установку/обновление из Safari)*

**Включить GitHub Pages для OTA-установки:**
- **Settings → Pages → Build and deployment → Source:** выбери **GitHub Actions**.
- *(Если репозиторий публичный, сама страница GitHub Pages тоже публична, но iOS разрешает установить Ad Hoc `.ipa` **только** на iPhone с зарегистрированным в профиле UDID.)*

### Шаг 7. Установка и обновления с iPhone (без ПК)
1. Запусти workflow **Build, Sign & Distribute AuraMusic iOS** во вкладке **Actions** (или просто сделай push в `main`).
2. Дождись зелёной галочки. В **Summary** появится ссылка вида:
   `https://<твой-логин>.github.io/<репозиторий>/`
3. Открой эту ссылку в **Safari на iPhone** и нажми **«Установить / Обновить»**.
4. Добавь страницу в закладки Safari (или на экран «Домой»). При каждом новом обновлении достаточно открыть её и нажать «Установить / Обновить» — приложение обновится поверх старого с сохранением всех данных.

*(Примечание для iOS 16+: для Ad Hoc сборок может потребоваться разово включить **Настройки → Конфиденциальность и безопасность → Режим разработчика**.)*

---

## Альтернатива: TestFlight (автообновления)
Если хочешь получать автообновления через официальное приложение **TestFlight**:
1. Создай приложение в [App Store Connect](https://appstoreconnect.apple.com) с тем же **Bundle ID**.
2. В **Users and Access → Integrations → App Store Connect API** создай ключ (роль **App Manager** или **Admin**), скачай `AuthKey_XXXXXX.p8`, запиши **Key ID** и **Issuer ID**.
3. На `developer.apple.com` создай профиль **Distribution → App Store Connect** и скачай `.mobileprovision`.
4. Добавь в GitHub Secrets:
   - `APPLE_APPSTORE_PROFILE_BASE64`
   - `ASC_API_KEY_ID`
   - `ASC_API_ISSUER_ID`
   - `ASC_API_KEY_P8_BASE64`
5. В **Actions → Run workflow** выбери `distribution_mode = testflight`. Добавь себя в **Internal Testing** в App Store Connect — ручной проверки Apple не требуется. В приложении TestFlight на iPhone включи **Автоматические обновления**.

---

## Одноразовый перенос данных со старой Sideloadly-версии

Так как у старой версии (бесплатный Apple ID) и новой версии (платный Apple Developer Account) **разные Team ID**, iOS при первом переходе установит новую версию как отдельное приложение. Все последующие обновления новой версии будут происходить **поверх** без переноса!

Чтобы не потерять данные при первом переходе:
> **Важно:** если старая версия **уже не открывается** с ошибкой «Профиль приложения больше не доступен», **не удаляй её** с iPhone! Один раз переустанови свежий `AuraMusic.ipa` через Sideloadly **поверх** тем же бесплатным Apple ID — приложение снова откроется со всеми старыми данными (и с обновлённым экспортом обрезки и кастомных текстов).

1. В старой версии AuraMusic открой **Settings → Export Library & Playlists Backup (.json)** и сохрани файл в «Файлы» (iCloud Drive / «На iPhone»). В бэкап теперь входят треки, избранное, плейлисты, обрезки треков (`trim`) и твои кастомные тексты песен!
2. В приложении **Файлы** на iPhone → **На iPhone → AuraMusic** скопируй папки `AuraDownloads` и `AuraLocalFiles` (там скачанные песни и пользовательские обложки) во временную папку.
3. Установи новую подписанную **AuraMusic** (Ad Hoc OTA или TestFlight) и открой её один раз.
4. Скопируй `AuraDownloads` и `AuraLocalFiles` внутрь новой папки **На iPhone → AuraMusic**.
5. В новой **AuraMusic** открой **Settings → Restore Library from Backup (.json)** и выбери сохранённый JSON-файл. Перезапусти приложение — все плейлисты, обложки, кастомные тексты и скачанные треки на месте!

---

## Подключение к машине Hyundai (Bluetooth и Apple CarPlay)

### Что работает сразу по Bluetooth (без дополнительных разрешений Apple)
- **Экран магнитолы Hyundai и кнопки на руле (AVRCP 1.6):** AuraMusic передаёт название трека, исполнителя, альбом, жанр, стабильный ID, обложку, позицию в очереди (`Трек X из Y`), а также принимает команды с руля и магнитолы (Play, Pause, Stop, Следующий/Предыдущий трек, Перемотка, Shuffle, Repeat и Избранное).
- **Режим авто как в Apple Music (на iPhone):** при подключении к Bluetooth Hyundai (`Hyundai`, `Elantra`, `Sonata`, `Tucson`, `Santa Fe`, `Creta`, `Solaris`, `Palisade`, `Kona`, `Ioniq`, `Kia`, `Genesis`, `Bluelink`, `ccNC` и др.) автоматически открывается (или предлагается баннером) крупный тёмный интерфейс с 4 вкладками (`Сейчас`, `Главная`, `Медиатека`, `Далее`), поддержкой горизонтальной ориентации и защитой от выключения экрана.
- Если Bluetooth вашей магнитолы называется нестандартно: подключите телефон и в **Settings → Car, Hyundai Bluetooth & CarPlay** нажмите **Remember "..." as Car Device** (или включите **Treat Any Bluetooth Audio as Car**).

### Как включить иконку AuraMusic на экране Hyundai через Apple CarPlay
1. После оформления платного **Apple Developer Program (\$99/год)** отправьте бесплатный запрос на **CarPlay Audio entitlement** (`com.apple.developer.carplay-audio`) в разделе Apple Developer CarPlay Request.
2. После одобрения включите **CarPlay Audio App** у вашего Bundle ID и пересоздайте Ad Hoc / App Store Provisioning Profile (обновив секрет в GitHub).
3. В GitHub → **Settings → Secrets and variables → Actions → Variables** добавьте переменную:
   - `ENABLE_CARPLAY_ENTITLEMENT` = `true`
4. Запустите сборку — в неё автоматически подключится `AuraMusic/Resources/AuraMusicCarPlay.entitlements`, и на экране Hyundai в CarPlay появится полноценный интерфейс AuraMusic с 4 вкладками (`Listen Now`, `Library`, `Playlists`, `Radio`) и экраном `Now Playing` (`Up Next`, Shuffle, Repeat, Избранное).
   *(Пока `ENABLE_CARPLAY_ENTITLEMENT` не включена, обычные Ad Hoc и Sideloadly сборки продолжают подписываться и работать без ошибок.)*
