test_that("project property helpers send authenticated requests to the project endpoint", {
  requests <- list()
  responses <- c(
    '{"params":{"randvar":"old","other":"keep"}}',
    '{"params":{"randvar":{"enabled":false,"count":0,"label":"","old":null,"tags":["one"]},"other":"keep"}}'
  )
  local_mocked_bindings(
    request_perform = function(req, ...) {
      requests[[length(requests) + 1L]] <<- req
      structure(list(
        url = req$url,
        status_code = 200L,
        headers = list(`Content-Type` = "application/json"),
        content = charToRaw(responses[[length(requests)]])
      ), class = "response")
    },
    .package = "httr"
  )

  host <- "https://protobi.example"
  endpoint <- paste0(host, "/api/v3/dataset/project/properties")
  expect_identical(protobi_get_project_properties("project", "test-key", host),
    list(params = list(randvar = "old", other = "keep")))

  value <- list(enabled = FALSE, count = 0L, label = "", old = NULL, tags = list("one"))
  updated <- protobi_put_project_properties("project", "test-key", "params.randvar", value, host)
  expect_identical(updated, list(params = list(randvar = value, other = "keep")))
  expect_identical(vapply(requests, `[[`, "", "method"), c("GET", "PUT"))
  expect_identical(vapply(requests, `[[`, "", "url"), rep(endpoint, 2))
  expect_identical(vapply(requests, function(req) req$headers[["x-api-key"]], ""), rep("test-key", 2))
  expect_identical(requests[[2]]$headers[["Content-Type"]], "application/json")
  expect_identical(jsonlite::fromJSON(rawToChar(requests[[2]]$options$postfields), simplifyVector = FALSE),
    list(key = "params.randvar", value = value))
})

test_that("a project property update requires one non-empty key", {
  local_mocked_bindings(
    request_perform = function(...) stop("Unexpected HTTP request"),
    .package = "httr"
  )

  for (key in list("", NA_character_, c("one", "two"))) {
    expect_error(protobi_put_project_properties("project", "test-key", key, FALSE),
      "propertykey must be a non-empty property name")
  }
})
