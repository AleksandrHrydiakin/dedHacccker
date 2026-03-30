# Remote File Access

Удалённый доступ к файлам Windows-компьютера (просмотр и скачивание) без белого IP, через VPS-туннель. Работает в фоне, без окна/трея, с автозапуском и реконнектом.

## Файлы

| Файл | Назначение |
|------|-----------|
| `config.json` | Настройки (VPS, порты, ключ авторизации, разрешённые пути) |
| `server.ps1` | Основной сервис: HTTP файл-сервер + SSH туннель + реконнект |
| `install.ps1` | Установщик: генерация ключей, создание Scheduled Task |
| `client.ps1` | Интерактивный клиент для удалённого доступа |
| `vps-setup.sh` | Скрипт настройки VPS (запустить на VPS) |

## Как работает

1. `server.ps1` запускает HTTP-сервер на `127.0.0.1:7719` с авторизацией по ключу (Bearer token)
2. SSH reverse tunnel пробрасывает этот порт на VPS (`VPS:8443 -> localhost:7719`)
3. Из любой точки мира подключаешься к `VPS:8443` с ключом авторизации
4. Scheduled Task запускает всё как SYSTEM, скрыто, при загрузке, с автоперезапуском

## Установка

### 1. Купить VPS (любой дешёвый, хоть $3/мес) и настроить

```bash
# На VPS:
bash vps-setup.sh 8443
```

### 2. Отредактировать `config.json`

```json
"vps": {
    "host": "123.45.67.89",
    "user": "root",
    "remote_port": 8443
}
```

### 3. Запустить установщик (от администратора)

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

Он сгенерирует:
- **Auth key** — для авторизации запросов (запишешь себе)
- **SSH key** — для подключения к VPS (покажет команду для добавления на VPS)

## Использование

### Интерактивный клиент

```powershell
.\client.ps1 -Server 123.45.67.89 -Key "YOUR_AUTH_KEY"
```

Команды клиента:

| Команда | Описание |
|---------|----------|
| `drives` | Список дисков |
| `ls [path]` | Содержимое директории |
| `cd <path>` | Сменить директорию |
| `info <path>` | Информация о файле/папке |
| `get <path> [local]` | Скачать файл |
| `search <query>` | Поиск файлов по имени |
| `ping` | Проверка соединения |
| `help` | Справка |
| `exit` | Выход |

### curl

```bash
# Список дисков
curl -H "Authorization: Bearer KEY" http://VPS:8443/api/drives

# Листинг папки
curl -H "Authorization: Bearer KEY" "http://VPS:8443/api/list?path=C:\Users"

# Скачать файл
curl -H "Authorization: Bearer KEY" "http://VPS:8443/api/download?path=C:\file.txt" -o file.txt

# Информация о файле
curl -H "Authorization: Bearer KEY" "http://VPS:8443/api/info?path=C:\file.txt"

# Поиск
curl -H "Authorization: Bearer KEY" "http://VPS:8443/api/search?path=C:\Users&q=document"
```

## API endpoints

| Endpoint | Описание |
|----------|----------|
| `/api/ping` | Проверка доступности |
| `/api/drives` | Список дисков |
| `/api/list?path=` | Содержимое директории |
| `/api/download?path=` | Скачивание файла |
| `/api/info?path=` | Информация о файле/папке |
| `/api/search?path=&q=` | Поиск файлов по имени |

## Безопасность

- Все запросы требуют `Authorization: Bearer <key>` header
- Можно ограничить доступные пути через `allowed_roots` / `denied_patterns` в конфиге
- SSH-подключение к VPS только по ключу (не паролю)
- Сервер слушает только на `127.0.0.1` — без туннеля не доступен извне

## Управление сервисом

```powershell
# Остановить
Stop-ScheduledTask -TaskName "RemoteFileAccess"

# Запустить
Start-ScheduledTask -TaskName "RemoteFileAccess"

# Удалить
powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall

# Логи
Get-Content service.log -Tail 50
```
