
#' Build the Protobi authentication header
#'
#' Internal helper returning the x-api-key header used to authenticate requests
#'
#' @param apikey API key for authentication
#' @return An httr add_headers object carrying the x-api-key header
protobi_auth_header <- function(apikey) {
  if (is.null(apikey)) {
    header <- httr::add_headers()
  } else {
    header <- httr::add_headers(`x-api-key` = apikey)
  }
  header
}

protobi_request <- function(method, url, apikey, task, ...) {
  handle <- NULL
  if (!is.null(apikey)) {
    # A session cookie takes precedence over the API key on the server.
    # Keep keyed requests out of the shared pool and disable cookies on redirects.
    handle <- httr::handle(url)
    curl::handle_setopt(handle$handle, cookiefile = NULL)
  }
  response <- method(url, protobi_auth_header(apikey), ..., handle = handle)
  httr::stop_for_status(response, task = task)
  response
}

#' Utility to read zipped CSV from URL
#'
#' This function reads a CSV from a URL in GZip format and returns a data frame
#' @param uri   Address of CSV
#' @param apikey  Optional API key. When supplied the request is made with httr using the x-api-key header
#' @export
protobi_read_csv_gzip <- function(uri, apikey=NULL) {
  if (is.null(apikey) && !grepl("^https?://", uri, ignore.case = TRUE)) {
    con <- gzcon(url(uri, open = "rb"))
  } else {
    # Keep TLS verification enabled for downloads without an API key.
    config <- if (is.null(apikey)) {
      httr::config(ssl_verifypeer = 1L, ssl_verifyhost = 2L)
    } else {
      httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L)
    }
    resp <- protobi_request(httr::GET, uri, apikey, "download Protobi data", config)
    con <- gzcon(rawConnection(httr::content(resp, as="raw")))
  }
  on.exit(close(con))
  txt <- readLines(con, warn=FALSE)
  tcn <- textConnection(txt)
  on.exit(close(tcn), add = TRUE)
  read.csv(tcn)
}

#' Poll Task Helper Function
#'
#' Internal helper function to poll a task manager callback until completion or timeout
#'
#' @param result Initial result object from API call with complete, callback, and message fields
#' @param host URL of the Protobi host
#' @param apikey API key for authentication
#' @param timeout_seconds Maximum time in seconds to wait for task completion
#' @return Final result object when complete or timed out
protobi_poll_task <- function(result, host, apikey, timeout_seconds) {
  if (!is.null(result$complete) && !result$complete && !is.null(result$callback)) {
    message("Task initiated. Polling for completion...")
    start_time <- Sys.time()

    while (TRUE) {
      elapsed <- as.numeric(difftime(Sys.time(), start_time, units="secs"))
      if (elapsed > timeout_seconds) {
        warning(paste("Timeout after", timeout_seconds, "seconds. Task may still be processing."))
        return(result)
      }

      if (elapsed < 60) {
        poll_interval <- 1
      } else if (elapsed < 120) {
        poll_interval <- 2
      } else if (elapsed < 180) {
        poll_interval <- 3
      } else {
        poll_interval <- 5
      }

      Sys.sleep(poll_interval)

      callback <- result$callback
      if (!grepl("^https?://", callback)) {
        callback_url <- paste0(host, callback)
      } else {
        callback_url <- callback
      }
      poll_response <- protobi_request(httr::GET, callback_url, apikey, "poll Protobi task",
        httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L))
      poll_content <- httr::content(poll_response, as="text", encoding="UTF-8")
      result <- jsonlite::fromJSON(poll_content)

      if (!is.null(result$complete) && result$complete) {
        message("Task completed successfully!")
        break
      }

      if (!is.null(result$message)) {
        message(paste("Status:", result$message))
      }
    }
  }

  return(result)
}


#' Get Data Function
#'
#' This function returns an R data frame representing the data in Protobi based on the parameters provided.
#'
#' @param projectid A character. Protobi project identifier.
#' @param tablekey A character. The key of your Protobi data table.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param host  Application host, default is https://app.protobi.com, or use https://rtanalytics.sermo.com for SERMO
#' @param formats  Optionally download and apply value formats as factors
#' @param titles   Optionally download and apply variable labels as column titles
#' @keywords protobi
#' @export
protobi_get_data <- function(projectid, tablekey, apikey, host="https://app.protobi.com", formats=FALSE, titles=FALSE) {

  uri <- paste0(host, "/api/v3/dataset/", projectid, "/data/", tablekey, "/csv")
  message(uri)
  df <- protobi_read_csv_gzip(uri, apikey)
  httr::set_config(httr::config(ssl_verifypeer = 0L))

  if(formats) {
    protobi_apply_formats(df, protobi_get_formats(projectid, apikey, host))
  }
  if(titles) {
    df <- protobi_apply_titles(df, protobi_get_titles(projectid, apikey, host))
  }
  df
}

#' Upload Data Function
#'
#' This function uploads data.frame content to Protobi
#'
#' @param df A data frame to upload to Protobi.
#' @param projectid A character. Protobi project identifier.
#' @param tablekey A character. The key of your Protobi data table.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param host URL, defaults to "https://app.protobi.com"
#' @param type Type of data, defaults to "data"
#' @param filename Optional name of file, defaults to "data.csv"
#' @param timeout_seconds Maximum time in seconds to wait for async task completion, defaults to 300 (5 minutes)
#' @param streaming Request streaming import for this upload. Defaults to \code{TRUE}.
#'   Set to \code{FALSE} to leave the choice to Protobi's server and card settings.
#' @param column_name_case Column name case to save on the blue card. Use
#'   \code{"preserve"}, \code{"upper"}, \code{"lower"}, or \code{NULL} to clear the setting.
#' @param description Description to save on the blue card. Use \code{NULL} to clear it.
#' @details Omit \code{column_name_case} and \code{description} to use the card's existing
#'   settings. To set either, supply the blue card's explicit key and use
#'   \code{type = "data"}. Protobi saves these settings before uploading and retains
#'   them if the upload fails.
#' @return A list with elements: complete (boolean), result (url when complete=true), and possibly callback (url) or message (string) when complete=false
#' @export
protobi_put_data <- function(df, projectid, tablekey, apikey,
                             host="https://app.protobi.com", type="data", filename="data.csv",
                             timeout_seconds=300, streaming=TRUE,
                             column_name_case=NULL, description=NULL) {
  if (!is.logical(streaming) || length(streaming) != 1L || is.na(streaming)) {
    stop("streaming must be TRUE or FALSE", call.=FALSE)
  }

  settings <- list(columnNameCase=column_name_case, description=description)
  settings <- settings[c(!missing(column_name_case), !missing(description))]
  # PATCH uses the literal key, while uploads can resolve aliases to the primary card.
  if (length(settings) && (!identical(type, "data") ||
      trimws(utils::URLdecode(tablekey)) %in% c("csv", "raw", "syntax", "null", "undefined"))) {
    stop("Column case and description require an explicit blue-card key and type = 'data'", call.=FALSE)
  }

  # Create a path for temporary output
  temp_path <- tempfile()
  # Ensure that temporary data is removed after protobi_put_data exits
  on.exit(tryCatch(unlink(temp_path), error=function(e) {}))

  utils::write.csv(df, temp_path, na="", row.names=FALSE)
  uri <- paste0(host, "/api/v3/dataset/", projectid, "/data/", tablekey)
  message(uri)

  config <- httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L)
  if (length(settings)) {
    protobi_request(
      httr::PATCH, uri, apikey, "save Protobi blue-card settings", config, httr::content_type_json(),
      body=jsonlite::toJSON(settings, auto_unbox=TRUE, null="null"), encode="raw"
    )
  }

  body <- list(
    file=httr::upload_file(temp_path, "text/csv"),
    type=type,
    filename=filename,
    useStreaming=if (streaming) "true" else "false"
  )
  response <- protobi_request(httr::POST, uri, apikey, "upload Protobi data", config,
    body=body, encode="multipart")

  content <- httr::content(response, as="text", encoding="UTF-8")
  result <- jsonlite::fromJSON(content)

  result <- protobi_poll_task(result, host, apikey, timeout_seconds)

  return(result)
}

#' Run Data Process Function
#'
#' This function executes a remote data process in Protobi
#'
#' @param projectid A character. Protobi project identifier.
#' @param tablekey A character. The key of your Protobi data table.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param host URL, defaults to "https://app.protobi.com"
#' @param timeout_seconds Maximum time in seconds to wait for async task completion, defaults to 300 (5 minutes)
#' @return A list with elements: complete (boolean), result (data when complete=true), and possibly callback (url) or message (string) when complete=false
#' @export
protobi_run_process <- function(projectid, tablekey, apikey, host="https://app.protobi.com", timeout_seconds=300) {
  uri <- paste0(host, "/api/v3/dataset/", projectid, "/data/", tablekey, "/run")
  message(uri)

  response <- protobi_request(httr::PUT, uri, apikey, "run Protobi process",
    httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L))

  content <- httr::content(response, as="text", encoding="UTF-8")
  result <- jsonlite::fromJSON(content)

  result <- protobi_poll_task(result, host, apikey, timeout_seconds)

  return(result)
}

#' Get Formats Function
#'
#' This function returns an R List representing the Format metadata in Protobi based on the parameters provided.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. e APIKEY from your account profile, https://app.protobi.com/account.
#' @return A list representing format metadata.
#' @keywords protobi
#' @export
protobi_get_formats <- function(projectid, apikey, host) {
  uri <- paste0(host, "/api/v3/dataset/", projectid,"/formats")
  message(uri)
  resp <- protobi_request(httr::GET, uri, apikey, "get Protobi formats",
    httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L))
  jsonlite::fromJSON(httr::content(resp, as="text", encoding="UTF-8"))
}

#' Get Titles Function
#'
#' This function returns an R List representing the Titles metadata in Protobi based on the parameters provided.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. e APIKEY from your account profile, https://app.protobi.com/account.
#' @return A list representing titles metadata
#' @keywords protobi
#' @export
protobi_get_titles <- function(projectid,  apikey, host) {
  uri <- paste0(host, "/api/v3/dataset/", projectid, "/titles")
  message(uri)
  resp <- protobi_request(httr::GET, uri, apikey, "get Protobi titles",
    httr::config(ssl_verifypeer = 0L, ssl_verifyhost = 0L))
  jsonlite::fromJSON(httr::content(resp, as="text", encoding="UTF-8"))
}


#' Internal helper function used to apply metadata to df
#'
#' Given df, metadata and updating function return df with updated columns
#' @param df A data.frame.
#' @param metadata A list.
#' @param updater A function that takes a column name and returns corresponding data with attached metadata.
#' @return df with metadata attached.
protobi_apply_meta <- function(df, metadata, updater) {
  # Get intersection of names of metadata object and data
  cols <- intersect(
    # excluding null entries i.e. {"col": null}
    # and empty objects i.e {"col": {}}
    # This is defensive approach, and might not be necessary
    names(metadata)[lengths(metadata) != 0],
    colnames(df)
  )
  cols
  df[cols] <- lapply(cols, updater)
  df
}

#' Apply Formats Function
#'
#' Given the data and format, this function replaces the values in the dataframe column with the format metadata values.
#'
#' @param df A data.frame.
#' @param formats A list with format metadata as returned by protobi_get_formats.
#' @return The df with levels adjusted according to formats.
#' @keywords protobi
#' @export
protobi_apply_formats <- function(df, formats) {
  protobi_apply_meta(df, formats, function(col) {
    fmt <- formats[[col]]
    factor(df[[col]], levels=fmt$levels, labels=fmt$labels)
  })
}

#' Apply Titles Function
#'
#' Given the data and titles, this function assigns the title (label) metadata to the R dataframe columns.
#'
#' @param df A data.frame.
#' @param titles A list with title metadata as returned from protobi_get_titles
#' @return df with metadata attached.
#' @keywords protobi
#' @export
protobi_apply_titles <- function(df, titles) {
  df_labels <- as.data.frame(unlist(titles))
  df_labels$colname <- rownames(df_labels)

  for (i in c(1:ncol(df))) {
    col_name <- df_labels[i,2]
    col_label <- df_labels[i,1]

    if (col_name %in% colnames(df)) {
      Hmisc::label(df[, col_name]) <- col_label
    }
  }
  df
}

#' Get properties directly via URL as an R object
#'
#' protobi_get_url() returns a json-translated R object based on a user-supplied URL.
#'
#' @param url A character. URL location of requested properties.
#' @param apikey A character. Optional API key sent via the x-api-key header.
#' @keywords protobi
#' @seealso [protobi_put_url()]
#' @return An R list or character value object. Type dependent on properties requested.
#' @export
protobi_get_url <- function(url, apikey=NULL) {

  resp <- protobi_request(httr::GET, url, apikey, "get Protobi URL")
  if (!httr::has_content(resp)) {warning(paste("requested content is empty:", resp$url))}

  con <- httr::content(resp, as = "text")
  if (!jsonlite::validate(con)) {con <- jsonlite::toJSON(con)}
  obj <- jsonlite::fromJSON(con)

  return(obj)

}

#' Upload properties directly via URL
#'
#' protobi_put_url() uploads a key.value pair based on a user-supplied URL.
#'
#' @param url A character. URL location of requested properties.
#' @param apikey A character. Optional API key sent via the x-api-key header.
#' @keywords protobi
#' @seealso [protobi_get_url()]
#' @return An httr response object
#' @export
protobi_put_url <- function(url, apikey=NULL) {

  url_encoded <- utils::URLencode(url, reserved = FALSE, repeated = FALSE)

  protobi_request(httr::PUT, url_encoded, apikey, "update Protobi URL")

}

protobi_project_properties_request <- function(method, projectid, apikey, host, task, ...) {
  url <- paste0(host, "/api/v3/dataset/", projectid, "/properties")
  response <- protobi_request(method, url, apikey, task, ...)
  jsonlite::fromJSON(httr::content(response, as = "text", encoding = "UTF-8"),
    simplifyVector = FALSE)
}

#' Read and update project properties
#'
#' Read all project properties or update one property. Updating a nested
#' property preserves the other properties in the project.
#'
#' @param projectid Protobi project identifier.
#' @param apikey API key for a user with admin access to the project.
#' @param host Protobi host URL.
#' @return The project's properties as an R list. The update returns the list
#'   after saving the new value.
#' @rdname protobi_project_properties
#' @export
protobi_get_project_properties <- function(projectid, apikey, host = "https://app.protobi.com") {
  protobi_project_properties_request(httr::GET, projectid, apikey, host,
    "get Protobi project properties")
}

#' @param propertykey A non-empty property name or a dotted path for a nested
#'   property.
#' @param value A value to send as JSON. Use \code{NULL} for JSON null, a named
#'   list for an object, and an unnamed list for an array, including a
#'   one-element array.
#' @rdname protobi_project_properties
#' @export
protobi_put_project_properties <- function(projectid, apikey, propertykey, value,
                                           host = "https://app.protobi.com") {
  if (!is.character(propertykey) || length(propertykey) != 1L ||
      is.na(propertykey) || !nzchar(propertykey)) {
    stop("propertykey must be a non-empty property name or dotted path", call. = FALSE)
  }

  body <- jsonlite::toJSON(list(key = propertykey, value = value),
    auto_unbox = TRUE, null = "null", digits = NA)
  protobi_project_properties_request(httr::PUT, projectid, apikey, host,
    "update Protobi project properties", httr::content_type_json(), body = body, encode = "raw")
}

#' Get properties
#'
#' protobi_get_properties() dynamically gets all supplied properties from Protobi.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param execkey A character. The key of your Protobi executable process.
#' @param propertykey A character. Accepts valid (not blank, NULL, or NA) non-nested lists, vectors, or character values of property key(s). If not supplied, returns all properties.
#' @param host URL, defaults to "https://app.protobi.com"
#' @seealso [protobi_put_properties()]
#' @return An R list or character value object. Type dependent on properties requested.
#' @export
protobi_get_properties <- function(projectid, apikey, execkey, propertykey = NULL, host = "https://app.protobi.com") {

  if (is.null(propertykey)) {

    url <- paste0(host, "/api/v3/dataset/", projectid, "/data/", execkey, "/properties")
    message(url)
    message("returning all properties")
    obj <- protobi_get_url(url, apikey)

  }

  if(!is.null(propertykey)) {

    if(is.list(propertykey) & purrr::pluck_depth(propertykey) > 2) {stop("'propertykey' cannot be a nested list")}
    if(purrr::some(propertykey, function(x) x == "" | is.null(x) | is.na(x))) {stop("'propertykey' cannot have blank, NULL, or NA values")}

    ls <- as.list(propertykey)
    names(ls) <- propertykey

    root <- paste0(host, "/api/v3/dataset/", projectid, "/data/", execkey, "/properties", "?key=")
    dest <- paste(names(ls), "", sep=" ")
    message(root)
    message(dest)

    ls <- purrr::map(ls, function(x) paste0(root, x))
    obj <- purrr::map(ls, function(x) protobi_get_url(x, apikey))
    obj <- purrr::list_flatten(obj, name_spec = "{outer}.{inner}")

  }

  return(obj)


}

#' Upload properties
#'
#' protobi_put_properties() dynamically uploads all supplied properties (as list key.value pairs) to Protobi.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param execkey A character. The key of your Protobi executable process.
#' @param propertykeyvalue A character. Accepts valid (not blank, NULL, or NA) non-nested named lists of property key.value pair(s).
#' @param host URL, defaults to "https://app.protobi.com"
#' @seealso [protobi_get_properties()]
#' @return An httr response object
#' @export
protobi_put_properties <- function(projectid, apikey, execkey, propertykeyvalue, host = "https://app.protobi.com") {

  if(!is.list(propertykeyvalue) | (is.list(propertykeyvalue) & length(names(propertykeyvalue)) == 0)) {stop("'propertykeyvalue' must be a named list")}
  if(purrr::pluck_depth(propertykeyvalue) > 2) {stop("'propertykeyvalue' cannot be a nested list")}
  if(purrr::some(lengths(propertykeyvalue), function(x) x > 1)) {stop("'propertykeyvalue' must have only key value pairs; no list elements with multiple values")}
  if(purrr::some(propertykeyvalue, function(x) x == "" | is.null(x) | is.na(x))) {stop("'propertykeyvalue' cannot have blank, NULL, or NA values")}
  if(purrr::some(names(propertykeyvalue), function(x) x == "")) {stop("all 'propertykeyvalue' values must have an accompanying non-blank name")}

  root <- paste0(host, "/api/v3/dataset/", projectid, "/data/", execkey, "/properties", "?key=")
  dest <- paste(names(propertykeyvalue), "", sep=" ")
  message(root)
  message(dest)

  ls <- purrr::lmap(propertykeyvalue, function(x) list(paste0(root, names(x), "&value=", x)))

  purrr::map(ls, function(x) protobi_put_url(x, apikey))

}

#' Execute process
#'
#' protobi_execute() executes a Protobi executable process.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param execkey A character. The key of your Protobi executable process.
#' @param host URL, defaults to "https://app.protobi.com"
#' @return An httr response object
#' @export
protobi_execute <- function(projectid, apikey, execkey, host = "https://app.protobi.com") {

  url <- paste0(host, "/api/v3/dataset/", projectid, "/data/", execkey, "/run")
  message(url)

  protobi_request(httr::PUT, url, apikey, "execute Protobi process")

}

#' Get data table details
#'
#' protobi_get_table_details() returns details of all data tables associated with a Protobi project's schema (default) or primary-table.
#'
#' @param projectid A character. Protobi project identifier.
#' @param apikey A character. The APIKEY from your account profile, https://app.protobi.com/account.
#' @param scopekey A character. Defaults to "schema", can also be "primary". Gathers either all schema-table names or all primary-table names.
#' @param host URL, defaults to "https://v4.protobi.com"
#' @param only_names TRUE/FALSE, defaults to FALSE. Use TRUE to return only data table names. Optionally use 'prune' in tandem to filter result.
#' @param prune Optional stringr-formatted pattern. Pattern match data table names to remove from result. only_names must be TRUE to use.
#' @return An R data frame
#' @export
protobi_get_table_details <- function(projectid, apikey, scopekey = "schema", host = "https://v4.protobi.com", only_names = FALSE, prune = NULL) {

  if (!scopekey %in% c("schema", "primary")) {stop("'scopekey' argument must be one of: 'schema' (default) or 'primary'")}
  if (!is.null(prune) & !only_names) {stop("'prune' argument can only be used if 'only_names' = TRUE")}

  if (scopekey == "primary") {

    if(host != "https://app.protobi.com") {
      host <- "https://app.protobi.com"
      cat("switching host to https://app.protobi.com; v3 to access", scopekey, fill = TRUE)
    }

    url <- paste0(host, "/api/v3/", "dataset", "/", projectid, "/tables")
    message(url)
    cat("returning current tables in primaryTable", fill = TRUE)
    if (only_names) {cat(paste0("returning only table names; pruned: '", prune, "'"), fill = TRUE)}
    obj <- protobi_get_url(url, apikey)
    obj <- dplyr::rename(obj, table_name = key)

    if (only_names) {
      obj <- dplyr::filter(obj, stringr::str_detect(type, "data"))
      obj <- dplyr::select(obj, table_name)
      if(!is.null(prune)) {obj <- dplyr::filter(obj, !stringr::str_detect(table_name, prune))}
    }
  }

  if (scopekey == "schema") {
    if(host != "https://v4.protobi.com") {
      host <- "https://v4.protobi.com"
      cat("switching host to https://v4.protobi.com; v4 to access", scopekey, fill = TRUE)
    }

    url <- paste0(host, "/api/v4/", "project", "/", projectid, "/tables")
    message(url)
    cat("returning all tables in schema", fill = TRUE)
    if (only_names) {cat(paste0("returning only table names; pruned: '", prune, "'"), fill = TRUE)}

    obj <- protobi_get_url(url, apikey)$rows
    obj <- dplyr::filter(obj, !stringr::str_detect(table_name, "_keys$|_rejects$"))

    if (only_names) {
      obj <- dplyr::select(obj, table_name)
      if(!is.null(prune)) {obj <- dplyr::filter(obj, !stringr::str_detect(table_name, prune))}
    }
  }

  output <- as.data.frame(obj)

  return(output)
}
