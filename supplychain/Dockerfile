FROM python:3.13-slim
WORKDIR /app

# Runtime deps only (the test deps in requirements.txt aren't needed in the image).
RUN pip install --no-cache-dir \
    fastmcp==3.3.1 \
    authlib==1.7.2 \
    fastapi==0.136.3 \
    "uvicorn[standard]==0.48.0" \
    httpx==0.28.1 \
    cryptography==48.0.0

COPY oauth_as.py api.py mcp_server.py seed.py entrypoint.sh ./
RUN chmod +x entrypoint.sh \
 && useradd --create-home --uid 10001 appuser && chown -R appuser /app
USER appuser

ENV PORT=8080 SC_ROLE=mcp
CMD ["./entrypoint.sh"]
