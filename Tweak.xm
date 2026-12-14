static BOOL isModelBlocked(NSString *modelId) {
    if (!modelId || modelId.length == 0) return YES;

    NSString *lower = [modelId lowercaseString];
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"^gemini-([0-9]+)" options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:lower options:0 range:NSMakeRange(0, lower.length)];
    if (!match) return YES;

    NSInteger major = [[lower substringWithRange:[match rangeAtIndex:1]] integerValue];
    return (major < 3);
}
