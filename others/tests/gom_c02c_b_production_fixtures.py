"""Generate isolated A catalog fixtures for the independent production tests."""
import argparse
from pathlib import Path
from shutil import copyfile

PROFILE = Path("data/economy_v1")

TABLES = {
    "base_types": [
        "B_DAIRY,酪農,LIVESTOCK,active", "B_SHEEP,羊,LIVESTOCK,active", "B_FODDER,飼料,AGRICULTURE,active",
        "B_GRAIN,穀物,AGRICULTURE,active", "B_SALT,製塩,SALT,active",
    ],
    "base_outputs": [
        "B_DAIRY,PR010,0.03", "B_DAIRY,PR046,0.06", "B_DAIRY,PR047,0.65", "B_DAIRY,PR071,0.02",
        "B_SHEEP,PR002,0.6", "B_SHEEP,PR046,0.15", "B_SHEEP,PR071,0.05",
        "B_FODDER,PR082,0.6", "B_SALT,PR006,1",
        "B_GRAIN,PR003,", "B_GRAIN,PR008,", "B_GRAIN,PR022,", "B_GRAIN,PR042,",
    ],
    "base_placements": [
        "RE0001,B_DAIRY,1,1,1", "RE0001,B_FODDER,1,1,1", "RE0002,B_DAIRY,1,1,1",
        "RE0002,B_SHEEP,1,1,1", "RE0003,B_SALT,1,1,1", "RE0003,B_GRAIN,0.5,2,1.5",
    ],
    "grain_outputs": [
        "RE0003,B_GRAIN,PR003,2.5", "RE0003,B_GRAIN,PR008,0",
        "RE0003,B_GRAIN,PR022,0", "RE0003,B_GRAIN,PR042,0",
    ],
    "processing_types": [
        "TOOL,工具,METALWORK,active", "MILL,製粉,FOOD,active", "BAKE,製パン,FOOD,active",
        "A,加工A,FOOD,active", "B,加工B,FOOD,active", "MULTI,多配分,TEXTILE,active",
        "LOOP1,循環1,FOOD,active", "LOOP2,循環2,FOOD,active",
    ],
    "recipes": [
        "TOOL,1,1,PR057", "MILL,1,2,PR083", "BAKE,1,1,PR017", "A,1,2,PR016", "B,1,3,PR027",
        "MULTI,1,2,PR028", "MULTI,2,2,PR029", "LOOP1,1,1,PR060", "LOOP2,1,1,PR061",
    ],
    "recipe_inputs": [
        "TOOL,1,PR001,1", "MILL,1,PR003,1", "BAKE,1,PR083,1", "A,1,PR001,1", "A,1,PR033,1",
        "B,1,PR001,1", "MULTI,1,PR002,1", "MULTI,2,PR002,1", "LOOP1,1,PR061,1", "LOOP2,1,PR060,1",
    ],
    "processing_placements": [
        "RE0001,TOOL,1,1,1", "RE0002,A,1,1,1", "RE0002,B,1,1,1",
        "RE0003,A,1,1,1", "RE0003,MILL,1,1,1", "RE0003,BAKE,1,1,1", "RE0003,MULTI,1,1,1",
        "RE0003,LOOP1,1,1,1", "RE0003,LOOP2,1,1,1",
    ],
    "recipe_shares": [
        "RE0001,TOOL,1,100", "RE0002,A,1,100", "RE0002,B,1,100",
        "RE0003,A,1,100", "RE0003,MILL,1,100", "RE0003,BAKE,1,100", "RE0003,MULTI,1,80", "RE0003,MULTI,2,20",
        "RE0003,LOOP1,1,100", "RE0003,LOOP2,1,100",
    ],
    "industry_requirements": [
        "B_DAIRY,PR082,0.15,1,supplement", "B_DAIRY,PR006,0.01,1,supplement",
        "B_DAIRY,PR057,0.1,3,maintenance", "B_DAIRY,PR088,0.2,5,maintenance",
        "B_SHEEP,PR082,0.08,1,supplement", "B_SHEEP,PR006,0.01,1,supplement",
        "B_SHEEP,PR057,0.1,3,maintenance", "B_SALT,PR001,0.2,1,supplement",
        "MILL,PR057,0.1,3,maintenance", "MILL,PR001,0.1,3,maintenance",
        "B_GRAIN,PR088,0.2,5,maintenance",
    ],
}


def make_fixtures(root):
    root.mkdir()
    for fixture in ("small", "reversed", "different", "supplement", "overflow"):
        path = root / fixture
        path.mkdir()
        copyfile(PROFILE / "metadata.json", path / "metadata.json")
        for file in PROFILE.glob("*.csv"):
            first, *rows = file.read_text().splitlines()
            rows = TABLES.get(file.stem, rows).copy()
            if fixture == "reversed":
                rows.reverse()
            elif fixture == "different" and file.stem == "products":
                rows[0] = rows[0].replace(",10,", ",11,", 1)
            elif fixture == "supplement" and file.stem == "industry_requirements":
                rows.append("MILL,PR006,0.1,1,supplement")
            elif fixture == "overflow" and file.stem == "base_placements":
                rows[0] = "RE0001,B_DAIRY,1e300,1e100,1"
            (path / file.name).write_text("\n".join([first, *rows]) + "\n")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    make_fixtures(parser.parse_args().output)
