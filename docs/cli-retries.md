# Hook delivery with Geared CLI 0.6.3

The CLI delivered all 10,001 saved hooks after a pause. A lost acknowledgement caused 4 duplicate deliveries. Each replay kept its event ID, event time and body.

**A successful hook exit does not prove that the CLI saved the event.** One valid input exceeded the 4 MiB read limit by 1 byte. The CLI skipped it without a warning or a loss record. A locked database also caused a loss, but the CLI reported that loss.

These results cover the [delivery guarantees](delivery-guarantees.md) for the hook queue. The test used an offline release build of tag `v0.6.3` on macOS ARM64. The executable reported `0.6.3+bc243075642e`. A local HTTP stub recorded requests to `/v1/hooks/batch`. The tests did not check PostgreSQL commits, server deduplication or OpenTelemetry delivery.

## Queue capacity and input limits

| Case | Observation |
| --- | --- |
| Pause delivery for 10,001 separate hook calls | The queue held 10,001 pending events with 0 failures. The stub accepted 100 batches of 100 events and 1 batch of 1 event. All 10,001 IDs matched. |
| Release the worker lock and add a hook | The new hook started a worker. It delivered 4 saved events and the new event in 1 request. |
| Hold a SQLite write lock during hook 5 of 6 | Hook 5 exited with code 0 and printed `Event lost` on standard error. The CLI delivered the other 5 events. The `enqueue_failed` record remained after recovery. |
| Submit valid JSON inputs of 4,194,303, 4,194,304 and 4,194,305 bytes | The pending counts were 1, 2 and 2. All 3 calls exited with code 0. The stub accepted 2 events. The loss field stayed null. |

The capacity run establishes a lower bound of 10,001 events. The 100-event limit applies to each request. A separate test filled a temporary filesystem. In the input test, the 4 MiB read limit cut off the closing JSON delimiter before the CLI could save the event.

## Full queue disk

The Linux ARM64 CLI came from the published v0.2.0 server image. Docker disabled networking and mounted a 1 MiB temporary filesystem at `GEARED_HOME`. The test held `worker.lock` and saved one event. It filled the remaining 954,368 bytes with a temporary file.

The next hook printed `Event lost` and returned success to the agent. After removal of the temporary file, the queue still held the original event. A third hook increased the count to 2. The loss record still showed `disk_full`.

## Oversized requests and individual acknowledgements

The stub set the limits in these tests. A normal response returned HTTP 200 with all event IDs in `accepted` and an empty `rejected` list.

- **Batch too large.** The stub returned HTTP 413 for more than 2 events. The CLI sent batches of 8, 4, 2, 2, 2 and 2 events. The last 4 requests delivered all 8 IDs.
- **One event too large.** The stub returned HTTP 413 above 1,000,000 request bytes. The CLI grouped 3 inputs of 400,000 bytes into batches of 2 and 1. It sent the 1,200,000-byte input alone in a 1,200,471-byte request. The stub rejected it and accepted the next small event. The CLI reported 4 sent, 1 rejected and 0 left.
- **Partial acknowledgement.** The stub accepted the first ID, rejected the second and omitted the third. The CLI automatically retried only the missing ID. It reported 2 sent, 1 rejected and 0 left.

In both cases with a failed event, `sync` exited with code 1. A second `sync` sent nothing. The failed count stayed at 1. The command `geared retry --dry-run --json` reported 1 eligible event. After the stub allowed the event, `geared retry --json` delivered the original ID. Check both `queue.pending` and `queue.failed` in `geared status --json`. A zero `left` count can exclude failed events.

## Temporary failures and recovery

The intervals below measure time between requests at the stub. The CLI varies the delay. Each case ended with 0 pending and 0 failed events.

| Case | Observation |
| --- | --- |
| HTTP 429 twice with `Retry-After: 2` | The CLI waited 2.153 seconds and 2.922 seconds. The stub then accepted 100 and 2 events. |
| HTTP 503 twice with `Retry-After: 2` | The CLI waited 2.552 seconds and 2.912 seconds. The stub then accepted 100 and 2 events. |
| HTTP 503 three times without a delay header | The intervals increased from 0.945 seconds to 1.860 seconds to 3.975 seconds. Request 4 delivered all 4 IDs. |
| Stop the worker after HTTP 429 with `Retry-After: 2` | An immediate manual retry respected the saved delay. The next request delivered all 4 IDs after 2.270 seconds. |
| Bind the port without listening | All 105 events stayed pending and delayed through 3 timeout checks. When the stub started listening, the worker delivered 100 and 5 events. |
| Record 4 IDs and close the connection without a response | The CLI reported `network` and retried after 0.870 seconds. The stub saw 8 event copies with 4 distinct IDs. |
| Record 4 IDs and withhold the response for 11 seconds | The CLI reported `timeout`. The stub saw the same 4 IDs again after 11.007 seconds. |

Both tests with two delay headers started with 101 pending events. The first batch reported 101 pending, including its 100 events. After the first failure, all 101 events had a delay. A new hook increased both counts to 102. The next batch reported 102 pending.

The retry results agree with the guide. The CLI kept unconfirmed events and honored the server delay. Queue and error headers changed on replay. The stub compared each ID, `x-geared-time` and event body. The last error can remain visible after delivery.

## Reproduce on macOS

Use a local Geared CLI checkout with tag `v0.6.3`, cached Cargo dependencies, Clang and Python through `uv`. Start in the server checkout. Set `CLI_DIR` to the path of the CLI checkout. Run the following blocks in the same shell. The first block builds in a new temporary directory. The small library supplies a synthetic hostname for the CLI processes.

```sh
set -eu
work=$(mktemp -d /tmp/geared-retries.XXXXXXXX)
cp scripts/test/cli_retries.py "$work/check.py"
cd "$CLI_DIR"
commit=$(git rev-parse 'v0.6.3^{}')
test "$commit" = bc243075642e3ad94ad7a7f882befa9fd9be5726
git archive v0.6.3 | tar -x -C "$work"
cd "$work"
GEARED_COMMIT=bc243075642e cargo build --offline --locked --release
cat > host.c <<'C'
#include <unistd.h>
#include <string.h>
static int synthetic(char *buf,size_t len){strlcpy(buf,"synthetic",len);return 0;}
__attribute__((used, section("__DATA,__interpose"))) static const void *pair[] = {(void*)synthetic,(void*)gethostname};
C
clang -dynamiclib host.c -o host.dylib
```

Each case creates a separate home and configures only a loopback address. The script holds the worker lock while the real hook commands populate the queue. It releases the lock before delivery. The script reads saved IDs from SQLite. It does not insert queue rows.

Run the [CLI probe](../scripts/test/cli_retries.py) for each case.

```sh
for scenario in cap resume write input split size partial 429 503 plain restart down lost timeout
do
    echo "$scenario"
    uv run --offline --no-project python -u check.py "$scenario"
done
```

Each request line shows the request number, event count, body size in bytes, pending count and interval in seconds. The final line shows the initial saved ID count, request count, distinct ID count and distinct accepted ID count. The initial count excludes hooks added after the worker lock opens.

## Input limit in CLI 0.6.4

The CLI now reports oversized input as `input_too_large` in `geared status` and `geared doctor`. The hook still lets the agent continue. The CLI cannot retry this input because it never entered the queue.

The boundary test used valid JSON at 4,194,303 bytes, 4,194,304 bytes and 4,194,305 bytes. The CLI accepted the first two inputs and reported the third. It accepted the next valid event.
