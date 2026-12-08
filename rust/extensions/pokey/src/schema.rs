use friday_plugin_abi::DescribeReply;

pub(crate) fn describe_reply() -> DescribeReply {
    DescribeReply {
        tools: Vec::new(),
        instructions: None,
        tick: None,
        uses: Vec::new(),
    }
}
