FROM python:3.13-slim
WORKDIR /app

# google-adk pins opentelemetry<=1.41.1 but chainlit needs >=1.42. A single
# `pip install -r` can hit an unsolvable resolver conflict, so install ADK first,
# then chainlit (which bumps otel to 1.42.1 -- works at runtime; pip just warns).
# Versions kept in sync with adk/requirements.txt.
RUN pip install --no-cache-dir google-adk==2.1.0 mcp==1.27.2 google-auth==2.53.0 itsdangerous==2.2.0 && \
    pip install --no-cache-dir chainlit==2.11.1

COPY . .

# Run as a non-root user (Chainlit writes .chainlit/.files under /app).
RUN useradd --create-home --uid 10001 appuser && chown -R appuser /app
USER appuser

ENV PORT=8080
CMD ["sh", "-c", "chainlit run app.py --host 0.0.0.0 --port ${PORT}"]
