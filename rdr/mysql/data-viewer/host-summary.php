<?php
include 'config.php';

// Per writer: rows stored, sequence range and missing sequence IDs. Writers
// number records consecutively, so (last_seq - first_seq + 1 - total_rows) > 0
// means rows are missing, i.e. data loss across a failover/relocate.
$sql = 'SELECT host, writer_id, COUNT(*) AS total_rows, '
     . 'MIN(seq_id) AS first_seq, MAX(seq_id) AS last_seq '
     . 'FROM `' . DB_TABLE . '` GROUP BY writer_id, host ORDER BY total_rows DESC';
$result = $db->query($sql);
if (!$result) {
    dv_fail('Query failed: ' . $db->error, 500);
}

$rows = [];
$grandTotal = 0;
$grandMissing = 0;
while ($row = $result->fetch_assoc()) {
    $row['missing'] = max(0, (int) $row['last_seq'] - (int) $row['first_seq'] + 1 - (int) $row['total_rows']);
    $grandTotal += (int) $row['total_rows'];
    $grandMissing += $row['missing'];
    $rows[] = $row;
}

function h($value)
{
    return htmlspecialchars((string) $value, ENT_QUOTES, 'UTF-8');
}
?>
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Host Summary</title>
    <link rel="stylesheet" href="style.css">
</head>
<body>
<div class="container">
    <h2 class="title">Data Written Per Host</h2>
    <p class="summary">Click a host or writer to view only its data.</p>

    <p class="summary">
        <?php echo count($rows); ?> writer(s), <?php echo number_format($grandTotal); ?> rows,
        <span class="<?php echo $grandMissing ? 'bad' : 'ok'; ?>">
            <?php echo number_format($grandMissing); ?> missing sequence ID(s)
        </span>
    </p>

    <div class="table-wrap">
        <table>
            <thead>
                <tr>
                    <th>Host</th>
                    <th>Writer ID</th>
                    <th>Total Rows</th>
                    <th>First Seq</th>
                    <th>Last Seq</th>
                    <th>Missing</th>
                </tr>
            </thead>
            <tbody>
            <?php foreach ($rows as $row) : ?>
                <tr>
                    <td><a href="index.php?writer_id=<?php echo urlencode($row['writer_id']); ?>"><?php echo h($row['host']); ?></a></td>
                    <td><a href="index.php?writer_id=<?php echo urlencode($row['writer_id']); ?>"><?php echo h($row['writer_id']); ?></a></td>
                    <td><?php echo number_format($row['total_rows']); ?></td>
                    <td><?php echo number_format($row['first_seq']); ?></td>
                    <td><?php echo number_format($row['last_seq']); ?></td>
                    <td class="<?php echo $row['missing'] ? 'bad' : 'ok'; ?>"><?php echo number_format($row['missing']); ?></td>
                </tr>
            <?php endforeach; ?>
            </tbody>
        </table>
    </div>

    <div class="nav">
        <a class="btn btn-secondary" href="index.php">Back to Main Page</a>
        <a class="btn" href="host-summary.php">Refresh</a>
    </div>
</div>
</body>
</html>
