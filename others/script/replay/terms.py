"""Measure learning on a fresh disposable Rime profile, without selecting whole terms."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from pypinyin import lazy_pinyin


PREFIXES = "青竹 云峰 星海 蓝湾 山海 松林 春江 秋月 北辰 北海 星辰 金桥".split()
HEADS = """
图书馆 音乐厅 研究中心 量子材料实验室 科学技术委员会 人工智能研究院 科技有限公司
生物技术有限公司 物理研究所 智慧交通联合实验室 大数据管理中心 计算机科学与技术学院
""".split()
TERMS = """
中华人民共和国 中华人民共和国国务院 全国人民代表大会常务委员会 中国人民政治协商会议
中国人民银行 中国科学院物理研究所 中国科学技术大学 北京大学医学部 北京协和医院
北京首都国际机场 上海虹桥火车站 中国国家博物馆 黑龙江省哈尔滨市 深圳证券交易所
北京地铁一号线 城乡居民基本医疗保险 个人所得税专项附加扣除 居民身份证 高速铁路客运站
高速公路服务区 新能源汽车充电站 无线局域网 路由器管理系统 计算机操作系统
人工智能大模型 中央处理器 自然语言处理 计算机辅助设计 机器学习算法 互联网信息服务
脑机接口技术 高性能计算集群 凝聚态物理学 超导量子计算机 量子力学 基因组测序技术
高温超导材料 二维半导体材料 自动驾驶汽车 常务委员会 工作日程安排 固态硬盘驱动器
电子邮件地址 智能手机操作系统 北斗卫星导航系统 可再生能源 高等教育出版社
移动通信基站
""".split()
SENTENCES = """
我今天想去超市买东西 你明天有时间吗 今天晚上我们一起吃饭 今天下班以后我去医院
我已经收到你的消息 我喜欢吃苹果 这个周末我们一起去公园 他现在正在开会
你可以帮我查一下吗 明天我再给你打电话 我刚刚买了一部手机 我们都非常喜欢这个地方
我想看一下明天的天气 我在北京读大学 老师今天没来上课 我去给你买一杯咖啡
北京今天有点冷 我们下午在图书馆学习 这台电脑需要重新启动 他去了一个很远的地方
下雨了我们回家吧 我的手机快没电了 你喜欢什么颜色 请把这份文件发给我 张老师今天开会
晚上吃什么 今天天气很好 我想买一辆自行车 明天要去看电影 今天下午我们三点出发
买完菜就回家 一起去吃饭吧 我在家 我们见面吧 天气很好 我马上到 我在路上 我去上班
我们去学校 你说得对
""".split()
MORE_SENTENCES = """
我明天去北京出差 现在外面下雨了 请把文件发到邮箱 这个地方很漂亮 天气越来越热了
他下班去了超市 朋友今天在图书馆看书 我已经回到家了 我们一起去学校吃饭
这个问题我还没有想好 你最近工作怎么样 我今天去超市买苹果 老师今天没去学校
下午我们去图书馆 这个东西好不好用 我们晚上还要开会 请打开窗户 北京今天有雨
我想了解一下 明天上午有课 早上我没吃饭 下班以后再说吧 这个消息是真的吗
今天下午要开会
""".split()


def replay(cmd, rows):
    proc = subprocess.run([*cmd, "--learn"], text=True, input="\n".join(rows) + "\n",
                          capture_output=True, check=True)
    if any(not line.startswith("librime ") for line in proc.stderr.splitlines()):
        raise RuntimeError(proc.stderr)
    return [row.split("\t") for row in proc.stdout.splitlines()]


def main(manager, group, *cmd):
    user = Path(cmd[-2])
    if (not user.is_absolute() or not (user / "build/rime_ice.schema.yaml").is_file()
            or any((user / p).exists() for p in (".git", "installation.yaml", "rime_ice.userdb"))):
        raise ValueError("Expected an unused disposable profile")
    terms, sentences = {
        "names": ([p + h for h in HEADS for p in PREFIXES], SENTENCES),
        "terms": (TERMS, MORE_SENTENCES),
    }[group]
    stream, again = [], []
    for text in terms + sentences:
        sounds = lazy_pinyin(text)
        stream.append("{BackSpace}")
        for ch, syllable in zip(text, sounds, strict=True):
            stream.append(f"{syllable}\t{ch}\tselect")
        initials = "".join(s[0] for s in sounds)
        mixed = "".join(s if i % 3 == 0 else s[0] for i, s in enumerate(sounds))
        again.append(f"{initials}\t{text}\tpeek")
        stream.extend(("{Return}", again[-1], f"{mixed}\t{text}\tpeek"))

    results = iter(replay(cmd, stream))
    persisted = replay(cmd, again)
    with TemporaryDirectory(dir=user) as tmp:
        dump = Path(tmp) / "entries.tsv"
        subprocess.run([manager, "-e", "rime_ice", dump], cwd=user, check=True)
        entries = dict(line.split("\t", 1) for line in dump.read_text().splitlines() if "\t" in line)

    hits = [0, 0, 0]
    learned, false_positives, commits = 0, [], 0
    for text, later in zip(terms + sentences, persisted, strict=True):
        for ch in text:
            op, _, ok = next(results)
            if op != "select" or ok != "1":
                raise RuntimeError(f"Cannot commit {ch} in {text}")
            commits += 1
        for i, row in enumerate((next(results), next(results), later)):
            if row[0] != "peek":
                raise RuntimeError(f"Unexpected operation in {text}")
            if text in terms:
                hits[i] += 0 < int(row[1]) <= 2
        if text in terms:
            learned += text in entries
        elif text in entries:
            false_positives.append(text)

    tick = int(entries["#@/tick"])
    if next(results, None) is not None or tick < commits + learned:
        raise RuntimeError("Unexpected replay length or user dictionary counter")
    print(f"{group} · 逐字上屏 {commits} 次，学习计数 {tick}。"
          f"{len(terms)} 个词的前两位命中量为简拼 {hits[0]}、混拼 {hits[1]}、重启后简拼 {hits[2]}。"
          f"整词入库 {learned}，日常整句入库 {len(false_positives)}/{len(sentences)}。")
    if false_positives:
        print("整句误学", *false_positives)


if __name__ == "__main__":
    main(*sys.argv[1:])
