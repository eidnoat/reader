use reqwest::blocking::Response;
use reqwest::header::RETRY_AFTER;
use reqwest::StatusCode;
use std::time::Duration;

pub(crate) const MAX_RETRIES: usize = 2;
pub(crate) const BACKOFF_MS: [u64; 2] = [500, 1500];
const MAX_RETRY_AFTER_SECS: u64 = 10;

pub(crate) fn is_retryable_status(status: StatusCode) -> bool {
    matches!(
        status,
        StatusCode::TOO_MANY_REQUESTS
            | StatusCode::BAD_GATEWAY
            | StatusCode::SERVICE_UNAVAILABLE
            | StatusCode::GATEWAY_TIMEOUT
    )
}

pub(crate) fn is_retryable_error(err: &reqwest::Error) -> bool {
    if err.is_builder() || err.is_redirect() {
        return false;
    }
    err.is_connect() || err.is_timeout() || err.is_request()
}

fn retry_delay(attempt: usize, resp: Option<&Response>) -> Duration {
    if let Some(r) = resp {
        if let Some(secs) = r
            .headers()
            .get(RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<u64>().ok())
        {
            return Duration::from_secs(secs.min(MAX_RETRY_AFTER_SECS));
        }
    }
    Duration::from_millis(BACKOFF_MS[attempt.min(BACKOFF_MS.len() - 1)])
}

pub(crate) enum RetryAttemptError<E> {
    Http(reqwest::Error),
    Other(E),
}

/// Execute an idempotent HTTP request with up to 2 exponential-backoff retries on
/// 429/502/503/504 or transient connection/timeout errors, respecting `Retry-After`.
/// Local setup errors (`RetryAttemptError::Other`) are returned immediately without sending.
pub(crate) fn send_with_retry_fallible<E, F>(
    mut attempt_fn: F,
) -> Result<Response, RetryAttemptError<E>>
where
    F: FnMut() -> Result<Response, RetryAttemptError<E>>,
{
    for attempt in 0..=MAX_RETRIES {
        match attempt_fn() {
            Ok(resp) => {
                if attempt < MAX_RETRIES && is_retryable_status(resp.status()) {
                    let delay = retry_delay(attempt, Some(&resp));
                    drop(resp);
                    std::thread::sleep(delay);
                    continue;
                }
                return Ok(resp);
            }
            Err(RetryAttemptError::Http(err)) => {
                if attempt < MAX_RETRIES && is_retryable_error(&err) {
                    let delay = retry_delay(attempt, None);
                    std::thread::sleep(delay);
                    continue;
                }
                return Err(RetryAttemptError::Http(err));
            }
            Err(RetryAttemptError::Other(err)) => return Err(RetryAttemptError::Other(err)),
        }
    }
    unreachable!()
}

/// Execute an idempotent HTTP request with up to 2 exponential-backoff retries on
/// 429/502/503/504 or transient connection/timeout errors, respecting `Retry-After`.
pub(crate) fn send_with_retry<F>(mut attempt_fn: F) -> Result<Response, reqwest::Error>
where
    F: FnMut() -> Result<Response, reqwest::Error>,
{
    match send_with_retry_fallible::<std::convert::Infallible, _>(|| {
        attempt_fn().map_err(RetryAttemptError::Http)
    }) {
        Ok(resp) => Ok(resp),
        Err(RetryAttemptError::Http(err)) => Err(err),
        Err(RetryAttemptError::Other(infallible)) => match infallible {},
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    #[test]
    fn send_with_retry_retries_503_then_succeeds() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = hits.clone();
        let handle = std::thread::spawn(move || {
            for i in 0..3 {
                let (mut stream, _) = listener.accept().unwrap();
                hits_srv.fetch_add(1, Ordering::SeqCst);
                let mut buf = [0u8; 1024];
                let _ = stream.read(&mut buf);
                if i < 2 {
                    let resp = "HTTP/1.1 503 Service Unavailable\r\nRetry-After: 0\r\nContent-Length: 4\r\nConnection: close\r\n\r\nbusy";
                    let _ = stream.write_all(resp.as_bytes());
                } else {
                    let resp =
                        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok";
                    let _ = stream.write_all(resp.as_bytes());
                }
            }
        });

        let client = reqwest::blocking::Client::new();
        let url = format!("http://{addr}/test");
        let resp = send_with_retry(|| client.get(&url).send()).unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        assert_eq!(resp.text().unwrap(), "ok");
        assert_eq!(hits.load(Ordering::SeqCst), 3);
        let _ = handle.join();
    }

    #[test]
    fn send_with_retry_does_not_retry_404() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = hits.clone();
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            hits_srv.fetch_add(1, Ordering::SeqCst);
            let mut buf = [0u8; 1024];
            let _ = stream.read(&mut buf);
            let resp =
                "HTTP/1.1 404 Not Found\r\nContent-Length: 7\r\nConnection: close\r\n\r\nmissing";
            let _ = stream.write_all(resp.as_bytes());
        });

        let client = reqwest::blocking::Client::new();
        let url = format!("http://{addr}/missing");
        let resp = send_with_retry(|| client.get(&url).send()).unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        let _ = handle.join();
    }
}
