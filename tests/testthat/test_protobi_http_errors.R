http_test_response <- function(req, status, body) {
  structure(list(
    url = req$url,
    status_code = status,
    headers = list(`Content-Type` = "text/plain"),
    content = charToRaw(body)
  ), class = "response")
}

test_that("an API-key request is isolated from the host's shared session cookie", {
  domain <- "cookie-test.protobi.example"
  host <- paste0("https://", domain)
  session_url <- paste0(host, "/session")
  properties_url <- paste0(host, "/properties")
  httr::handle_reset(host)
  on.exit(httr::handle_reset(host), add = TRUE)

  local_mocked_bindings(
    request_perform = function(req, handle, ...) {
      if (identical(req$url, session_url)) {
        cookie <- paste0("Set-Cookie: sessionId=fixture-session; domain=", domain, "; path=/")
        curl::handle_setopt(handle, cookielist = cookie)
      }
      body <- jsonlite::toJSON(list(
        session = "sessionId" %in% curl::handle_cookies(handle)$name,
        api_key = as.list(req$headers)[["x-api-key"]]
      ), auto_unbox = TRUE, null = "null")
      http_test_response(req, 200L, body)
    },
    .package = "httr"
  )

  expect_identical(protobi_get_url(session_url), list(session = TRUE, api_key = NULL))
  response <- protobi_put_url(properties_url, apikey = "fixture-key")
  expect_identical(jsonlite::fromJSON(rawToChar(response$content)),
    list(session = FALSE, api_key = "fixture-key"))
  expect_identical(protobi_get_url(properties_url), list(session = TRUE, api_key = NULL))
})

test_that("downloads report an HTTP error before parsing a rejected response", {
  local_mocked_bindings(
    request_perform = function(req, ...) http_test_response(req, 401L, "Unauthorized"),
    .package = "httr"
  )

  host <- "https://protobi.example"
  expect_error(protobi_get_data("project", "table", "invalid-key", host),
    "HTTP 401.*download Protobi data", class = "http_401")
  expect_error(protobi_read_csv_gzip(paste0(host, "/data.csv.gz")),
    "HTTP 401.*download Protobi data", class = "http_401")
})

test_that("metadata reads and uploads report the operation and HTTP status", {
  local_mocked_bindings(
    request_perform = function(req, ...) http_test_response(req, 404L, "Not Found"),
    .package = "httr"
  )

  host <- "https://protobi.example"
  expect_error(protobi_get_formats("project", "key", host),
    "HTTP 404.*get Protobi formats", class = "http_404")
  expect_error(protobi_get_titles("project", "key", host),
    "HTTP 404.*get Protobi titles", class = "http_404")
  expect_error(protobi_put_data(data.frame(id = 1L), "project", "table", "key", host),
    "HTTP 404.*upload Protobi data", class = "http_404")
})

test_that("process execution reports errors from the initial request and polling", {
  start_status <- 503L
  local_mocked_bindings(
    request_perform = function(req, ...) {
      if (req$method == "PUT" && start_status == 202L) {
        return(http_test_response(req, 202L, '{"complete":false,"callback":"/tasks/1"}'))
      }
      http_test_response(req, 503L, "Service Unavailable")
    },
    .package = "httr"
  )

  host <- "https://protobi.example"
  expect_error(protobi_run_process("project", "table", "key", host),
    "HTTP 503.*run Protobi process", class = "http_503")

  start_status <- 202L
  expect_error(protobi_run_process("project", "table", "key", host),
    "HTTP 503.*poll Protobi task", class = "http_503")
})

test_that("network failures retain the transport error and its cause", {
  failure <- structure(list(message = "Could not resolve host", call = NULL),
    class = c("curl_error_couldnt_resolve_host", "curl_error", "error", "condition"))
  local_mocked_bindings(
    request_perform = function(req, ...) stop(failure),
    .package = "httr"
  )

  expect_error(protobi_get_data("project", "table", "key", "https://protobi.example"),
    "Could not resolve host", class = "curl_error_couldnt_resolve_host")
})
