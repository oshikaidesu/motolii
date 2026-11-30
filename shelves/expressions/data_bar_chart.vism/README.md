# Data Bar Chart

Turns a shape's copies into an animated bar chart driven directly by a CSV or JSON table (falls back to the bundled `chart_data.csv` sample).

## Quick Tips

1. **Match copy count**: Set `Copies` to at least the number of rows in your data (e.g. `6`–`8`). Extra copies beyond the row count are automatically hidden.
2. **Custom data**: Attach a `.csv` or `.json` file with `value` and optional `color` (`#RRGGBB`) columns to the layer's `data_file`.
3. **Play from t = 0**: Bars grow sequentially with a staggered cubic ease-out over `Grow Duration`.

## Parameters

- **Bar Spacing**: Horizontal distance between bars in pixels.
- **Max Height Scale**: Vertical scale factor for the maximum value row.
- **Grow Duration (s)**: Rise animation length per bar.
