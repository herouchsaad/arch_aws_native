import time
from fastapi import FastAPI, Request, Response
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST

app = FastAPI()
REQS = Counter("http_requests_total", "Total requests", ["method", "path", "status"])
LAT = Histogram("http_request_duration_seconds", "Request latency", ["path"])
items = [{"id": 1, "name": "demo"}]

@app.middleware("http")
async def metrics_mw(request: Request, call_next):
    start = time.time()
    response = await call_next(request)
    path = request.url.path
    if path != "/metrics":
        REQS.labels(request.method, path, response.status_code).inc()
        LAT.labels(path).observe(time.time() - start)
    return response

@app.get("/health")
def health():
    return {"status": "ok"}

@app.get("/items")
def list_items():
    return items

@app.post("/items")
def add_item(item: dict):
    item["id"] = len(items) + 1
    items.append(item)
    return item

@app.get("/load")
def load():
    # burns CPU so we can trigger the HPA later
    return {"result": sum(i * i for i in range(300000))}

@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
