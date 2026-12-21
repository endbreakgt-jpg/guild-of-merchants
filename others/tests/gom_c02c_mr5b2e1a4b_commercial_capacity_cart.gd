extends SceneTree
const P = preload("res://scripts/mr5b_policy.gd")
const M = preload("res://scripts/mr5a_profit.gd")
const R = preload("res://scripts/mr5b_position.gd")

func _initialize():
    var args = OS.get_cmdline_user_args()
    var file = FileAccess.open(args[0],FileAccess.READ)
    var result = FileAccess.open(args[1],FileAccess.WRITE)
    while file.get_position()<file.get_length():
        var input = JSON.parse_string(file.get_line())
        var data = input[1]
        var dst = input[0].dst
        var mode = input[0].mode
        var plan := {}
        if mode=="profit":
            plan = M.candidate(data,dst)
        elif mode=="position":
            plan = R.estimate(data,input[2],input[0].src,dst,data.neighbors[dst].observed)
        else:
            plan = P.choose(data)
        result.store_line(JSON.stringify([input[0],plan],"",true,true))
    result.close()
    print("cart PASS")
    quit()
