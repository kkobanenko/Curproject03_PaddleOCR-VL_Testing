"""
OCR Service - Микросервис для обработки изображений с помощью PaddleOCR-VL
Автор: AI Assistant
Описание: Сервис для распознавания текста и таблиц в изображениях PDF документов
"""

import asyncio
import logging
import os
from typing import Dict, List, Optional
from pathlib import Path
import json
import time
from datetime import datetime

import redis
import psycopg2
from fastapi import FastAPI, HTTPException, BackgroundTasks
from pydantic import BaseModel
from prometheus_client import Counter, Histogram, Gauge, generate_latest, CONTENT_TYPE_LATEST
from fastapi.responses import Response
import structlog

# Настройка логирования
structlog.configure(
    processors=[
        structlog.stdlib.filter_by_level,
        structlog.stdlib.add_logger_name,
        structlog.stdlib.add_log_level,
        structlog.stdlib.PositionalArgumentsFormatter(),
        structlog.processors.TimeStamper(fmt="iso"),
        structlog.processors.StackInfoRenderer(),
        structlog.processors.format_exc_info,
        structlog.processors.UnicodeDecoder(),
        structlog.processors.JSONRenderer()
    ],
    context_class=dict,
    logger_factory=structlog.stdlib.LoggerFactory(),
    wrapper_class=structlog.stdlib.BoundLogger,
    cache_logger_on_first_use=True,
)

logger = structlog.get_logger()

# Prometheus метрики
REQUEST_COUNT = Counter('ocr_requests_total', 'Total OCR requests', ['method', 'endpoint'])
REQUEST_DURATION = Histogram('ocr_request_duration_seconds', 'OCR request duration')
PROCESSING_TIME = Histogram('ocr_processing_duration_seconds', 'OCR processing time')
ACTIVE_PROCESSES = Gauge('ocr_active_processes', 'Number of active OCR processes')
ERROR_COUNT = Counter('ocr_errors_total', 'Total OCR errors', ['error_type'])

# Модели данных
class OCRRequest(BaseModel):
    """Модель запроса на OCR обработку"""
    image_path: str
    task_id: str
    options: Optional[Dict] = {}

class OCRResponse(BaseModel):
    """Модель ответа OCR сервиса"""
    task_id: str
    status: str
    result: Optional[Dict] = None
    error: Optional[str] = None
    processing_time: Optional[float] = None

class HealthResponse(BaseModel):
    """Модель ответа health check"""
    status: str
    timestamp: str
    version: str
    dependencies: Dict[str, str]

# Инициализация FastAPI приложения
app = FastAPI(
    title="OCR Service",
    description="Микросервис для обработки изображений с помощью PaddleOCR-VL",
    version="1.0.0"
)

# Глобальные переменные
redis_client: Optional[redis.Redis] = None
db_connection: Optional[psycopg2.extensions.connection] = None
ocr_pipeline = None

# Конфигурация
REDIS_URL = os.getenv('REDIS_URL', 'redis://redis:6379')
DATABASE_URL = os.getenv('DATABASE_URL', 'postgresql://paddleocr_user:paddleocr_password@database:5432/paddleocr_db')

@app.on_event("startup")
async def startup_event():
    """Инициализация сервиса при запуске"""
    global redis_client, db_connection, ocr_pipeline
    
    logger.info("Запуск OCR Service...")
    
    try:
        # Подключение к Redis
        redis_client = redis.from_url(REDIS_URL)
        redis_client.ping()
        logger.info("Подключение к Redis установлено")
        
        # Подключение к базе данных
        db_connection = psycopg2.connect(DATABASE_URL)
        logger.info("Подключение к базе данных установлено")
        
        # Инициализация PaddleOCR-VL
        logger.info("Инициализация PaddleOCR-VL...")
        from paddleocr import PaddleOCRVL
        ocr_pipeline = PaddleOCRVL()
        logger.info("PaddleOCR-VL инициализирован успешно")
        
    except Exception as e:
        logger.error("Ошибка при инициализации сервиса", error=str(e))
        raise

@app.on_event("shutdown")
async def shutdown_event():
    """Очистка ресурсов при остановке"""
    global redis_client, db_connection
    
    logger.info("Остановка OCR Service...")
    
    if redis_client:
        redis_client.close()
    
    if db_connection:
        db_connection.close()

@app.get("/health", response_model=HealthResponse)
async def health_check():
    """Проверка состояния сервиса"""
    dependencies = {}
    
    # Проверка Redis
    try:
        redis_client.ping()
        dependencies["redis"] = "healthy"
    except:
        dependencies["redis"] = "unhealthy"
    
    # Проверка базы данных
    try:
        with db_connection.cursor() as cursor:
            cursor.execute("SELECT 1")
        dependencies["database"] = "healthy"
    except:
        dependencies["database"] = "unhealthy"
    
    # Проверка OCR pipeline
    try:
        if ocr_pipeline is not None:
            dependencies["ocr_pipeline"] = "healthy"
        else:
            dependencies["ocr_pipeline"] = "unhealthy"
    except:
        dependencies["ocr_pipeline"] = "unhealthy"
    
    overall_status = "healthy" if all(status == "healthy" for status in dependencies.values()) else "unhealthy"
    
    return HealthResponse(
        status=overall_status,
        timestamp=datetime.utcnow().isoformat(),
        version="1.0.0",
        dependencies=dependencies
    )

@app.get("/metrics")
async def metrics():
    """Эндпоинт для Prometheus метрик"""
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

@app.post("/process", response_model=OCRResponse)
async def process_image(request: OCRRequest, background_tasks: BackgroundTasks):
    """Обработка изображения с помощью OCR"""
    REQUEST_COUNT.labels(method="POST", endpoint="/process").inc()
    
    start_time = time.time()
    
    try:
        # Проверка существования файла
        image_path = Path(request.image_path)
        if not image_path.exists():
            ERROR_COUNT.labels(error_type="file_not_found").inc()
            raise HTTPException(status_code=404, detail="Файл изображения не найден")
        
        # Обновление статуса задачи
        await update_task_status(request.task_id, "processing")
        
        # Добавление задачи в фоновые задачи
        background_tasks.add_task(process_image_task, request)
        
        processing_time = time.time() - start_time
        REQUEST_DURATION.observe(processing_time)
        
        return OCRResponse(
            task_id=request.task_id,
            status="processing",
            processing_time=processing_time
        )
        
    except Exception as e:
        ERROR_COUNT.labels(error_type="processing_error").inc()
        logger.error("Ошибка при обработке изображения", error=str(e))
        raise HTTPException(status_code=500, detail=str(e))

async def process_image_task(request: OCRRequest):
    """Фоновая задача обработки изображения"""
    ACTIVE_PROCESSES.inc()
    start_time = time.time()
    
    try:
        logger.info("Начало обработки изображения", task_id=request.task_id, image_path=request.image_path)
        
        # Обработка изображения с помощью PaddleOCR-VL
        with PROCESSING_TIME.time():
            result = ocr_pipeline.predict(str(request.image_path))
        
        # Сохранение результата в Redis
        result_data = {
            "task_id": request.task_id,
            "status": "completed",
            "result": result,
            "processing_time": time.time() - start_time,
            "timestamp": datetime.utcnow().isoformat()
        }
        
        redis_client.setex(
            f"ocr_result:{request.task_id}",
            3600,  # TTL 1 час
            json.dumps(result_data, default=str)
        )
        
        # Сохранение в базу данных
        await save_result_to_db(request.task_id, result)
        
        # Обновление статуса задачи
        await update_task_status(request.task_id, "completed")
        
        logger.info("Обработка изображения завершена", task_id=request.task_id, processing_time=time.time() - start_time)
        
    except Exception as e:
        ERROR_COUNT.labels(error_type="task_error").inc()
        logger.error("Ошибка в фоновой задаче", task_id=request.task_id, error=str(e))
        
        # Сохранение ошибки
        error_data = {
            "task_id": request.task_id,
            "status": "failed",
            "error": str(e),
            "processing_time": time.time() - start_time,
            "timestamp": datetime.utcnow().isoformat()
        }
        
        redis_client.setex(
            f"ocr_result:{request.task_id}",
            3600,
            json.dumps(error_data, default=str)
        )
        
        await update_task_status(request.task_id, "failed", str(e))
    
    finally:
        ACTIVE_PROCESSES.dec()

@app.get("/result/{task_id}", response_model=OCRResponse)
async def get_result(task_id: str):
    """Получение результата обработки"""
    REQUEST_COUNT.labels(method="GET", endpoint="/result").inc()
    
    try:
        # Получение результата из Redis
        result_data = redis_client.get(f"ocr_result:{task_id}")
        
        if not result_data:
            raise HTTPException(status_code=404, detail="Результат не найден")
        
        result = json.loads(result_data)
        
        return OCRResponse(
            task_id=task_id,
            status=result["status"],
            result=result.get("result"),
            error=result.get("error"),
            processing_time=result.get("processing_time")
        )
        
    except Exception as e:
        logger.error("Ошибка при получении результата", task_id=task_id, error=str(e))
        raise HTTPException(status_code=500, detail=str(e))

async def update_task_status(task_id: str, status: str, error: Optional[str] = None):
    """Обновление статуса задачи в базе данных"""
    try:
        with db_connection.cursor() as cursor:
            cursor.execute(
                "UPDATE tasks SET status = %s, error = %s, updated_at = %s WHERE task_id = %s",
                (status, error, datetime.utcnow(), task_id)
            )
            db_connection.commit()
    except Exception as e:
        logger.error("Ошибка при обновлении статуса задачи", task_id=task_id, error=str(e))

async def save_result_to_db(task_id: str, result: Dict):
    """Сохранение результата в базу данных"""
    try:
        with db_connection.cursor() as cursor:
            cursor.execute(
                "INSERT INTO ocr_results (task_id, result_data, created_at) VALUES (%s, %s, %s)",
                (task_id, json.dumps(result, default=str), datetime.utcnow())
            )
            db_connection.commit()
    except Exception as e:
        logger.error("Ошибка при сохранении результата в БД", task_id=task_id, error=str(e))

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8002)
