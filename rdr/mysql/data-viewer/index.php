<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Data Viewer</title>
    <link rel="stylesheet" href="style.css">
</head>
<body>
<div class="container">

    <div class="nav">
        <a class="btn" href="host-summary.php">View Data Written Per Host</a>
    </div>

    <div class="toolbar">
        <div>
            <input type="checkbox" id="auto-refresh">
            <label for="auto-refresh">Auto-refresh (5s)</label>
        </div>
        <div>
            <label for="limit">Records per Page:</label>
            <select id="limit">
                <option value="25" selected>25</option>
                <option value="50">50</option>
                <option value="250">250</option>
                <option value="500">500</option>
            </select>
        </div>
    </div>

    <div id="filter" class="filter" hidden></div>
    <div id="data-info">Loading...</div>
    <div id="status" class="status"></div>

    <div class="table-wrap">
        <table id="data-table">
            <thead></thead>
            <tbody></tbody>
        </table>
    </div>

    <div id="pagination-controls" class="pagination"></div>

</div>

<script>
(function () {
    'use strict';

    var PAGE_RANGE = 15;
    var REFRESH_MS = 5000;
    var currentPage = 1;
    var writerId = new URLSearchParams(window.location.search).get('writer_id') || '';
    var timer = null;
    var requestId = 0;

    var limitSelect = document.getElementById('limit');
    var autoRefresh = document.getElementById('auto-refresh');
    var thead = document.querySelector('#data-table thead');
    var tbody = document.querySelector('#data-table tbody');
    var info = document.getElementById('data-info');
    var status = document.getElementById('status');
    var pagination = document.getElementById('pagination-controls');

    function setStatus(text, isError) {
        status.textContent = text;
        status.className = 'status' + (isError ? ' error' : '');
    }

    var MAX_CELL_CHARS = 24;

    function cell(tag, text) {
        var el = document.createElement(tag);
        var value = text === null ? '' : String(text);
        el.textContent = value; // textContent: DB values are never parsed as HTML
        if (tag === 'td' && value.length > MAX_CELL_CHARS) {
            el.className = 'long';
            el.title = value;
        }
        return el;
    }

    function loadData(page) {
        var myRequest = ++requestId;
        currentPage = page;
        var url = 'load-data.php?page=' + encodeURIComponent(page) +
                  '&limit=' + encodeURIComponent(limitSelect.value) +
                  (writerId ? '&writer_id=' + encodeURIComponent(writerId) : '');

        fetch(url, { cache: 'no-store' })
            .then(function (response) {
                return response.json().then(function (body) {
                    if (!response.ok) { throw new Error(body.error || ('HTTP ' + response.status)); }
                    return body;
                });
            })
            .then(function (data) {
                if (myRequest !== requestId) { return; } // a newer request superseded this one
                render(data);
                setStatus('Last updated ' + new Date().toLocaleTimeString(), false);
            })
            .catch(function (err) {
                if (myRequest !== requestId) { return; }
                // Keep the last good data on screen; during failover this is expected.
                setStatus('Failed to load data: ' + err.message, true);
            });
    }

    function render(data) {
        currentPage = data.page;

        var headRow = document.createElement('tr');
        data.columns.forEach(function (name) { headRow.appendChild(cell('th', name)); });
        thead.replaceChildren(headRow);

        var rows = data.data.map(function (row) {
            var tr = document.createElement('tr');
            row.forEach(function (value) { tr.appendChild(cell('td', value)); });
            return tr;
        });
        tbody.replaceChildren.apply(tbody, rows);

        var start = data.totalRows === 0 ? 0 : (data.page - 1) * data.limit + 1;
        var end = Math.min(data.page * data.limit, data.totalRows);
        info.textContent = 'Showing ' + start + ' to ' + end + ' of ' + data.totalRows + ' entries';

        renderPagination(data);
    }

    function pageButton(label, page, active) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'page-link' + (active ? ' active' : '');
        btn.textContent = label;
        btn.setAttribute('data-page', page);
        return btn;
    }

    function renderPagination(data) {
        var startPage = Math.max(1, data.page - Math.floor(PAGE_RANGE / 2));
        var endPage = Math.min(data.totalPages, startPage + PAGE_RANGE - 1);
        startPage = Math.max(1, endPage - PAGE_RANGE + 1);

        var buttons = [];
        if (data.page > 1) { buttons.push(pageButton('Previous', data.page - 1, false)); }
        for (var i = startPage; i <= endPage; i++) {
            buttons.push(pageButton(String(i), i, i === data.page));
        }
        if (data.page < data.totalPages) { buttons.push(pageButton('Next', data.page + 1, false)); }
        pagination.replaceChildren.apply(pagination, buttons);
    }

    if (writerId) {
        var filterBox = document.getElementById('filter');
        var clear = document.createElement('a');
        clear.href = 'index.php';
        clear.textContent = 'Clear filter';
        filterBox.append('Showing only data written by: ', cell('strong', writerId), ' ', clear);
        filterBox.hidden = false;
    }

    pagination.addEventListener('click', function (event) {
        var target = event.target.closest('.page-link');
        if (target) { loadData(parseInt(target.getAttribute('data-page'), 10)); }
    });

    limitSelect.addEventListener('change', function () { loadData(1); });

    autoRefresh.addEventListener('change', function () {
        if (autoRefresh.checked) {
            timer = setInterval(function () { loadData(currentPage); }, REFRESH_MS);
        } else {
            clearInterval(timer);
            timer = null;
        }
    });

    loadData(1);
})();
</script>
</body>
</html>
