#include <gtest/gtest.h>

#include <rapidjson/document.h>

#include <filesystem>
#include <fstream>

#include "document/scripts/data_bind.h"

namespace motolii {
namespace {

TEST(DataBind, ParsesCsvAndJsonWithRowSelection) {
  const auto csvPath =
      std::filesystem::temp_directory_path() / "motolii_test_chart.csv";
  {
    std::ofstream out(csvPath);
    out << "label,value,note\n";
    out << "Tokyo,92.5,\"Main, Hub\"\n";
    out << "Osaka,64,West\n";
  }
  {
    const std::string json = data_bind_json(csvPath.generic_string(), 1);
    rapidjson::Document d;
    ASSERT_FALSE(d.Parse(json.c_str()).HasParseError());
    EXPECT_EQ(d["count"].GetInt(), 2);
    EXPECT_EQ(d["index"].GetInt(), 1);
    EXPECT_STREQ(d["row"]["label"].GetString(), "Osaka");
    EXPECT_DOUBLE_EQ(d["row"]["value"].GetDouble(), 64.0);
    EXPECT_STREQ(d["rows"][0]["note"].GetString(), "Main, Hub");
    EXPECT_DOUBLE_EQ(d["rows"][0]["value"].GetDouble(), 92.5);
  }
  std::filesystem::remove(csvPath);

  const auto jsonPath =
      std::filesystem::temp_directory_path() / "motolii_test_chart.json";
  {
    std::ofstream out(jsonPath);
    out << R"([{"name":"A","score":10},{"name":"B","score":25}])";
  }
  {
    const std::string json = data_bind_json(jsonPath.generic_string(), 0);
    rapidjson::Document d;
    ASSERT_FALSE(d.Parse(json.c_str()).HasParseError());
    EXPECT_EQ(d["count"].GetInt(), 2);
    EXPECT_STREQ(d["row"]["name"].GetString(), "A");
    EXPECT_EQ(d["row"]["score"].GetInt(), 10);
  }
  std::filesystem::remove(jsonPath);
}

}  // namespace
}  // namespace motolii
