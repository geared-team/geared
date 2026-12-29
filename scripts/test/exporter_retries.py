import os

os.environ.clear()
os.environ["OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE"] = "DELTA"
from http.server import BaseHTTPRequestHandler
from socketserver import TCPServer
from threading import Thread
from time import monotonic

from opentelemetry.exporter.otlp.proto.http.log_exporter import OTLPLogExporter
from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
from opentelemetry.proto.collector.logs.v1.logs_service_pb2 import (
    ExportLogsServiceRequest,
)
from opentelemetry.proto.collector.metrics.v1.metrics_service_pb2 import (
    ExportMetricsServiceRequest,
)
from opentelemetry.sdk.logs import LoggerProvider
from opentelemetry.sdk.logs.export import BatchLogRecordProcessor
from opentelemetry.sdk.metrics import MeterProvider
from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
from opentelemetry.sdk.resources import Resource
from requests import Session


def run(signal, case):
    logs = signal == "logs"
    attempts, accepted, results = [], [], []
    path = "/v1/" + signal

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            assert self.path == path and body == attempts[-1][1]
            if case == "short" and len(attempts) <= 4:
                return
            if case == "long" and not results:
                return
            if logs:
                req = ExportLogsServiceRequest.FromString(body)
                items = req.resource_logs[0].scope_logs[0].log_records
            else:
                req = ExportMetricsServiceRequest.FromString(body)
                total = req.resource_metrics[0].scope_metrics[0].metrics[0].sum
                assert total.aggregation_temporality == 1
                items = total.data_points
            ids = [i.attributes[0].value.int_value for i in items]
            first = len(attempts) == 1
            status = 200
            if first and case in (503, 429):
                status = case
            if case == 413 and len(body) > 1024:
                status = 413
            if case == "busy" and not results:
                status = 503
            if status == 200:
                accepted.extend(ids)
                if first and case == "lost":
                    return
            self.send_response(status)
            if status in (503, 429):
                self.send_header("Retry-After", "2")
            self.send_header("Content-Type", "application/x-protobuf")
            self.send_header("Content-Length", "0")
            self.end_headers()

    class Recorder(Session):
        def send(self, request, **kw):
            attempts.append([monotonic(), request.body, "disconnect"])
            response = super().send(request, **kw)
            attempts[-1][2] = response.status_code
            return response

    class Exporter(OTLPLogExporter if logs else OTLPMetricExporter):
        def export(self, *args, **kw):
            result = super().export(*args, **kw)
            results.append(result.name)
            return result

    server = TCPServer(("127.0.0.1", 0), Handler)
    Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
    session = Recorder()
    session.trust_env = False
    exporter = Exporter(
        endpoint=f"http://127.0.0.1:{server.server_address[1]}{path}",
        session=session,
        timeout=10,
    )
    resource = Resource({"service.name": "synthetic"})
    if logs:
        provider = LoggerProvider(resource=resource)
        provider.add_log_record_processor(
            BatchLogRecordProcessor(exporter, schedule_delay_millis=60000)
        )
        logger = provider.get_logger("test")

        def emit(attrs):
            logger.emit(body="test", attributes=attrs)
    else:
        reader = PeriodicExportingMetricReader(
            exporter, export_interval_millis=float("inf")
        )
        provider = MeterProvider(resource=resource, metric_readers=[reader])
        counter = provider.get_meter("test").create_counter("events")

        def emit(attrs):
            counter.add(1, attrs)

    for i in range(3):
        emit({"id": i, "pad": "x" * 512 if case == 413 else ""})
    provider.force_flush()
    n = len(attempts)
    emit({"id": 3})
    provider.force_flush()
    provider.shutdown()
    server.shutdown()
    server.server_close()
    print(
        signal,
        case,
        results,
        accepted,
        len(attempts[0][1]),
        [(round(t - attempts[0][0], 3), code) for t, _, code in attempts],
    )
    assert len({body for _, body, _ in attempts[:n]}) == 1
    failed = case in (413, "busy", "long")
    expected = [] if failed else [0, 1, 2]
    if case == "lost":
        expected *= 2
    assert len(attempts) == n + 1 and accepted == expected + [3]
    assert results == ["FAILURE" if failed else "SUCCESS", "SUCCESS"]
    if case in (503, 429, "busy"):
        assert all(attempts[i][0] - attempts[i - 1][0] >= 2 for i in range(1, n))


for case in (503, 413, 429, "short", "lost", "busy", "long"):
    for signal in ("logs", "metrics"):
        run(signal, case)
