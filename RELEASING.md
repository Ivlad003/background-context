# Випуск Background Context для macOS

Канал оновлень веде на [appcast.xml останнього стабільного релізу](https://github.com/Ivlad003/background-context/releases/latest/download/appcast.xml). Зберігайте цей файл у кожному стабільному релізі застосунку. Релізи окремого сервера позначайте як `--latest=false`, щоб не змінити канал macOS.

## Підготовка

1. Оновіть `CFBundleShortVersionString` та збільште цілий номер `CFBundleVersion` у Resources/Info.plist. Використовуйте Mac з Apple Silicon. Для публічної збірки перевірте обидві моделі Whisper за інструкцією в README.
2. Запустіть `bash Scripts/test.sh` та `bash Scripts/test-voice.sh`. Перевірте окремо мікрофон і звук програм за [інструкцією](Audio.md).
3. Приберіть попередній експорт цієї версії з dist, зберігши його окремо. Скрипти не перезаписують наявний комплект. Для локального випуску можна використати щойно перевірений експорт тієї самої версії, якщо вихідні файли не змінювалися.
4. Проєкт використовує [Sparkle](https://sparkle-project.org/documentation/) 2.11.0. Scripts/sparkle.sh перевіряє контрольну суму завантаженого архіву. Приватний ключ EdDSA належить обліковому запису `app.background-context.mac` у В’язці ключів Mac видавця. У застосунку є лише відкритий ключ. Збережіть захищену резервну копію приватного ключа за правилами Sparkle. Не додавайте секретів до репозиторію, журналів або файлів релізу. Не замінюйте ключ без процедури ротації.

## Локальний підпис

```sh
bash Scripts/release.sh --local
```

Цей режим створює пакет з підписом ad hoc і перевіряє його. Окремо підписує ZIP та XML для Sparkle. Він не проходить нотаризації Apple. Вкажіть це в описі релізу.

## Developer ID і нотаризація

Потрібні [Developer ID Application з приватним ключем](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/), Xcode з notarytool та stapler і профіль облікових даних Apple у В’язці ключів. Після отримання доступу створіть профіль інтерактивно. Для BC_DEVELOPER_ID використайте повну назву сертифіката з першої команди.

```sh
security find-identity -v -p codesigning
xcrun notarytool store-credentials "BC-Notary"
export BC_NOTARY_PROFILE="BC-Notary"
export BC_DEVELOPER_ID="Developer ID Application: Example Company (TEAMID)"
bash Scripts/release.sh --apple
```

Режим Apple вимагає нової збірки. Спочатку перевіряє сертифікат та доступність профілю. Далі підписує допоміжні процеси Sparkle, фреймворк і застосунок з Hardened Runtime та часовою міткою. Після [нотаризації Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) зі статусом Accepted скрипт прикріплює квиток, пакує архів, розпаковує його та перевіряє stapler, codesign і Gatekeeper. За помилки процес зупиняється. Для цього каналу беріть саме архів із папки релізу, оскільки початковий експорт у dist не містить квитка.

## Публікація

Сценарій готує `dist/release-v<версія>/` з ZIP, appcast.xml і SHA256SUMS.txt. Він перевіряє ідентифікатор застосунку, номери версії та збірки, адресу й розмір ZIP та обидва підписи. Нічого не публікує автоматично.

Створіть тег із префіксом v на перевіреному коміті. Додайте всі три файли до чернетки GitHub Release. Звірте контрольні суми перед публікацією. Після публікації як Latest перевірте анонімне завантаження та виконайте у встановленій програмі **Перевірити оновлення…** або запустіть її виконуваний файл з аргументом `--sparkle-probe`. Ця команда лише читає інформацію про реліз. Перевірте на тестовій копії попередньої версії повне встановлення і повторний запуск. Не редагуйте підписаний XML вручну.
