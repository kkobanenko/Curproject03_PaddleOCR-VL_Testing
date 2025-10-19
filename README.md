# PaddleOCR-VL PDF Table Extraction Project

## Архитектура CI/CD

### Целевая инфраструктура
- **Сервер**: 192.168.0.100 (ProxMox)
- **Панель управления**: https://192.168.0.100:8006
- **Учетные данные**: root / P@55word!
- **CI/CD**: GitHub Actions + ProxMox API

### Микросервисная архитектура

```
┌─────────────────────────────────────────────────────────────┐
│                    GitHub Repository                        │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────┐ │
│  │   Source Code   │  │  GitHub Actions │  │   Secrets   │ │
│  │                 │  │                 │  │             │ │
│  └─────────────────┘  └─────────────────┘  └─────────────┘ │
└─────────────────────────────────────────────────────────────┘
                                │
                                ▼
┌─────────────────────────────────────────────────────────────┐
│                   ProxMox Server                           │
│                    192.168.0.100                           │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────┐ │
│  │   LXC Container │  │   LXC Container │  │   LXC       │ │
│  │  PDF Processing │  │   OCR Service   │  │  Container  │ │
│  │     Service     │  │                 │  │ Excel Export│ │
│  └─────────────────┘  └─────────────────┘  └─────────────┘ │
│  ┌─────────────────┐  ┌─────────────────┐  ┌─────────────┐ │
│  │   LXC Container │  │   LXC Container │  │   LXC       │ │
│  │   API Gateway   │  │   Database      │  │  Container  │ │
│  │                 │  │   (PostgreSQL)  │  │ Monitoring │ │
│  └─────────────────┘  └─────────────────┘  └─────────────┘ │
└─────────────────────────────────────────────────────────────┘
```

### Компоненты системы

1. **PDF Processing Service** - конвертация PDF в изображения
2. **OCR Service** - обработка изображений с PaddleOCR-VL
3. **Table Extraction Service** - извлечение и структурирование таблиц
4. **Excel Export Service** - сохранение таблиц в XLSX
5. **API Gateway** - маршрутизация запросов между сервисами
6. **Database Service** - хранение метаданных и результатов
7. **Monitoring Service** - мониторинг состояния сервисов

### Сеть
- **app_network**: Docker сеть для связи между контейнерами
- **Порты**: 8080 (API Gateway), 5432 (PostgreSQL), 3000 (Monitoring)

## Установка и настройка

### 1. Подготовка ProxMox сервера
```bash
# Подключение к серверу
ssh root@192.168.0.100

# Создание пользователя для CI/CD
useradd -m -s /bin/bash deploy
usermod -aG docker deploy
```

### 2. Настройка GitHub Actions
- Секреты в GitHub:
  - `PROXMOX_HOST`: 192.168.0.100
  - `PROXMOX_USER`: deploy
  - `SSH_PRIVATE_KEY`: приватный SSH ключ
  - `PROXMOX_PASSWORD`: пароль для ProxMox API

### 3. Развертывание сервисов
```bash
# Клонирование репозитория
git clone <repository-url>
cd CurProject03_PaddlOCR-VL_testing

# Запуск всех сервисов
docker-compose up -d
```

## Использование

### API Endpoints
- `POST /api/pdf/upload` - загрузка PDF файла
- `GET /api/pdf/{id}/status` - статус обработки
- `GET /api/pdf/{id}/tables` - получение извлеченных таблиц
- `GET /api/pdf/{id}/download/{table_id}` - скачивание таблицы в XLSX

### Пример использования
```bash
# Загрузка PDF
curl -X POST -F "file=@document.pdf" http://192.168.0.100:8080/api/pdf/upload

# Проверка статуса
curl http://192.168.0.100:8080/api/pdf/{id}/status

# Получение таблиц
curl http://192.168.0.100:8080/api/pdf/{id}/tables
```

## Мониторинг
- **Grafana**: http://192.168.0.100:3000
- **Prometheus**: http://192.168.0.100:9090
- **Логи**: `docker-compose logs -f [service_name]`
