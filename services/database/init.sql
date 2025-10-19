-- SQL скрипт для инициализации базы данных PaddleOCR-VL PDF Table Extraction
-- Автор: AI Assistant
-- Описание: Создание таблиц для хранения задач, результатов и метаданных

-- Создание расширений
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pg_trgm";

-- Таблица для хранения задач обработки
CREATE TABLE IF NOT EXISTS tasks (
    id SERIAL PRIMARY KEY,
    task_id UUID DEFAULT uuid_generate_v4() UNIQUE NOT NULL,
    file_name VARCHAR(255) NOT NULL,
    file_path TEXT NOT NULL,
    file_size BIGINT,
    mime_type VARCHAR(100),
    status VARCHAR(50) DEFAULT 'pending' NOT NULL,
    error TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
    completed_at TIMESTAMP WITH TIME ZONE
);

-- Таблица для хранения результатов OCR обработки
CREATE TABLE IF NOT EXISTS ocr_results (
    id SERIAL PRIMARY KEY,
    task_id UUID REFERENCES tasks(task_id) ON DELETE CASCADE,
    page_number INTEGER,
    result_data JSONB NOT NULL,
    processing_time FLOAT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Таблица для хранения извлеченных таблиц
CREATE TABLE IF NOT EXISTS extracted_tables (
    id SERIAL PRIMARY KEY,
    task_id UUID REFERENCES tasks(task_id) ON DELETE CASCADE,
    page_number INTEGER NOT NULL,
    table_number INTEGER NOT NULL,
    table_data JSONB NOT NULL,
    excel_file_path TEXT,
    bbox JSONB, -- координаты таблицы на странице
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Таблица для хранения метаданных файлов
CREATE TABLE IF NOT EXISTS file_metadata (
    id SERIAL PRIMARY KEY,
    task_id UUID REFERENCES tasks(task_id) ON DELETE CASCADE,
    metadata_key VARCHAR(100) NOT NULL,
    metadata_value TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Таблица для хранения статистики обработки
CREATE TABLE IF NOT EXISTS processing_stats (
    id SERIAL PRIMARY KEY,
    task_id UUID REFERENCES tasks(task_id) ON DELETE CASCADE,
    service_name VARCHAR(100) NOT NULL,
    processing_time FLOAT NOT NULL,
    memory_usage BIGINT,
    cpu_usage FLOAT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Таблица для хранения пользователей (если потребуется аутентификация)
CREATE TABLE IF NOT EXISTS users (
    id SERIAL PRIMARY KEY,
    username VARCHAR(100) UNIQUE NOT NULL,
    email VARCHAR(255) UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    is_active BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Таблица для хранения API ключей
CREATE TABLE IF NOT EXISTS api_keys (
    id SERIAL PRIMARY KEY,
    user_id INTEGER REFERENCES users(id) ON DELETE CASCADE,
    key_hash VARCHAR(255) UNIQUE NOT NULL,
    name VARCHAR(100) NOT NULL,
    is_active BOOLEAN DEFAULT TRUE,
    last_used TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Индексы для оптимизации запросов
CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status);
CREATE INDEX IF NOT EXISTS idx_tasks_created_at ON tasks(created_at);
CREATE INDEX IF NOT EXISTS idx_tasks_task_id ON tasks(task_id);

CREATE INDEX IF NOT EXISTS idx_ocr_results_task_id ON ocr_results(task_id);
CREATE INDEX IF NOT EXISTS idx_ocr_results_page_number ON ocr_results(page_number);

CREATE INDEX IF NOT EXISTS idx_extracted_tables_task_id ON extracted_tables(task_id);
CREATE INDEX IF NOT EXISTS idx_extracted_tables_page_number ON extracted_tables(page_number);
CREATE INDEX IF NOT EXISTS idx_extracted_tables_bbox ON extracted_tables USING GIN(bbox);

CREATE INDEX IF NOT EXISTS idx_file_metadata_task_id ON file_metadata(task_id);
CREATE INDEX IF NOT EXISTS idx_file_metadata_key ON file_metadata(metadata_key);

CREATE INDEX IF NOT EXISTS idx_processing_stats_task_id ON processing_stats(task_id);
CREATE INDEX IF NOT EXISTS idx_processing_stats_service_name ON processing_stats(service_name);
CREATE INDEX IF NOT EXISTS idx_processing_stats_created_at ON processing_stats(created_at);

-- Функция для автоматического обновления updated_at
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ language 'plpgsql';

-- Триггеры для автоматического обновления updated_at
CREATE TRIGGER update_tasks_updated_at BEFORE UPDATE ON tasks
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_users_updated_at BEFORE UPDATE ON users
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- Функция для очистки старых записей
CREATE OR REPLACE FUNCTION cleanup_old_records()
RETURNS INTEGER AS $$
DECLARE
    deleted_count INTEGER := 0;
BEGIN
    -- Удаление задач старше 30 дней со статусом completed или failed
    DELETE FROM tasks 
    WHERE status IN ('completed', 'failed') 
    AND created_at < CURRENT_TIMESTAMP - INTERVAL '30 days';
    
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    
    -- Удаление статистики старше 90 дней
    DELETE FROM processing_stats 
    WHERE created_at < CURRENT_TIMESTAMP - INTERVAL '90 days';
    
    RETURN deleted_count;
END;
$$ LANGUAGE plpgsql;

-- Представления для удобного доступа к данным
CREATE OR REPLACE VIEW task_summary AS
SELECT 
    t.task_id,
    t.file_name,
    t.status,
    t.created_at,
    t.completed_at,
    CASE 
        WHEN t.completed_at IS NOT NULL AND t.created_at IS NOT NULL 
        THEN EXTRACT(EPOCH FROM (t.completed_at - t.created_at))
        ELSE NULL 
    END as total_processing_time,
    COUNT(et.id) as tables_extracted,
    COUNT(ocr.id) as pages_processed
FROM tasks t
LEFT JOIN extracted_tables et ON t.task_id = et.task_id
LEFT JOIN ocr_results ocr ON t.task_id = ocr.task_id
GROUP BY t.task_id, t.file_name, t.status, t.created_at, t.completed_at;

-- Представление для статистики по сервисам
CREATE OR REPLACE VIEW service_stats AS
SELECT 
    service_name,
    COUNT(*) as total_requests,
    AVG(processing_time) as avg_processing_time,
    MIN(processing_time) as min_processing_time,
    MAX(processing_time) as max_processing_time,
    AVG(memory_usage) as avg_memory_usage,
    AVG(cpu_usage) as avg_cpu_usage,
    DATE_TRUNC('hour', created_at) as hour_bucket
FROM processing_stats
WHERE created_at >= CURRENT_TIMESTAMP - INTERVAL '24 hours'
GROUP BY service_name, DATE_TRUNC('hour', created_at)
ORDER BY hour_bucket DESC, service_name;

-- Вставка начальных данных
INSERT INTO users (username, email, password_hash) VALUES 
('admin', 'admin@paddleocr.local', '$2b$12$LQv3c1yqBWVHxkd0LHAkCOYz6TtxMQJqhN8/LewdBPj4J/8Qz8K2K') -- пароль: admin123
ON CONFLICT (username) DO NOTHING;

-- Создание роли для приложения
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'paddleocr_app') THEN
        CREATE ROLE paddleocr_app;
    END IF;
END
$$;

-- Предоставление прав роли
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO paddleocr_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO paddleocr_app;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO paddleocr_app;

-- Комментарии к таблицам
COMMENT ON TABLE tasks IS 'Таблица для хранения задач обработки PDF файлов';
COMMENT ON TABLE ocr_results IS 'Таблица для хранения результатов OCR обработки';
COMMENT ON TABLE extracted_tables IS 'Таблица для хранения извлеченных таблиц';
COMMENT ON TABLE file_metadata IS 'Таблица для хранения метаданных файлов';
COMMENT ON TABLE processing_stats IS 'Таблица для хранения статистики обработки';
COMMENT ON TABLE users IS 'Таблица пользователей системы';
COMMENT ON TABLE api_keys IS 'Таблица API ключей для аутентификации';

-- Комментарии к колонкам
COMMENT ON COLUMN tasks.task_id IS 'Уникальный идентификатор задачи';
COMMENT ON COLUMN tasks.status IS 'Статус обработки: pending, processing, completed, failed';
COMMENT ON COLUMN extracted_tables.bbox IS 'Координаты таблицы на странице в формате JSON';
COMMENT ON COLUMN processing_stats.processing_time IS 'Время обработки в секундах';
COMMENT ON COLUMN processing_stats.memory_usage IS 'Использование памяти в байтах';
COMMENT ON COLUMN processing_stats.cpu_usage IS 'Использование CPU в процентах';
